import type { AIProvider, ProviderUsage } from "./api";
import { verificationUrl } from "./providerUsage";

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

/** The account the action names, when this viewer manages it: Core lists an account in full
 *  (`added_by_me`, email) only to the member who added it and to admins. */
export function verifiableAccount(action: AccountAction | undefined, providers: readonly AIProvider[] | null | undefined, isAdmin: boolean): AIProvider | undefined {
  if (!action) return undefined;
  const account = providers?.find(p => p.id === action.provider_id && p.provider_type === action.provider_type);
  return account && (isAdmin || account.added_by_me === true) ? account : undefined;
}

/** Where "Verify with Google" goes: the same page Inference opens for that account. */
export function accountVerificationUrl(action: AccountAction | undefined, providers: readonly AIProvider[] | null | undefined, usage: ProviderUsage | undefined, isAdmin: boolean): string | null {
  const account = verifiableAccount(action, providers, isAdmin);
  if (!account) return null;
  return verificationUrl(usage, account.account_email || usage?.account_email || undefined);
}
