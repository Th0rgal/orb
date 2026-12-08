import type { AIProvider } from "./api";

/** What a failed turn's `error` event names when Google asks the owner to verify the
 *  Antigravity account the turn used: Orb's provider id, never Google's URL or the email
 *  (Core's `turnErrorPayload`; docs/spec-cards/account-verification-action.md). */
export interface AccountAction { kind: "verify_account"; provider_type: "antigravity"; provider_id: string }

export function parseAccountAction(raw: unknown): AccountAction | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const a = raw as Record<string, unknown>;
  if (a.kind !== "verify_account" || a.provider_type !== "antigravity") return undefined;
  if (typeof a.provider_id !== "string" || !a.provider_id.trim()) return undefined;
  return { kind: "verify_account", provider_type: "antigravity", provider_id: a.provider_id };
}

export const LOCAL_ANTIGRAVITY_VERIFY_URL = "https://accounts.google.com/AccountChooser?continue=https%3A%2F%2Fantigravity.google%2F";

/** True when an error message is Google's Antigravity account verification refusal (never Orb's local relay refusal). */
export function isAntigravityVerificationText(message: string): boolean {
  const s = message.toLowerCase();
  return !s.includes("orb's local antigravity relay refused") && (s.includes("verify this antigravity account") || s.includes("verify your account"));
}

/** The account the action names, when this viewer manages it: Core lists an account in full
 *  (`added_by_me`, email) only to the member who added it and to admins. */
export function verifiableAccount(action: AccountAction | undefined, providers: readonly AIProvider[] | null | undefined, isAdmin: boolean): AIProvider | undefined {
  if (!action) return undefined;
  const account = providers?.find(p => p.id === action.provider_id && p.provider_type === action.provider_type);
  return account && (isAdmin || account.added_by_me === true) ? account : undefined;
}
