import type { AIProvider, ProviderUsage } from "./api";
import { verifiableAccount, type AccountAction } from "./accountAction";
import { verificationUrl } from "./providerUsage";

// Loaded on click only: `providerUsage` stays out of the startup bundle.
/** Where "Verify with Google" goes: the same page Inference opens for that account. */
export function accountVerificationUrl(action: AccountAction | undefined, providers: readonly AIProvider[] | null | undefined, usage: ProviderUsage | undefined, isAdmin: boolean): string | null {
  const account = verifiableAccount(action, providers, isAdmin);
  if (!account) return null;
  return verificationUrl(usage, account.account_email || usage?.account_email || undefined);
}
