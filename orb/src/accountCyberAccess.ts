/** Special cyber access of a subscription account as Core reports it in
 * `cyber_access` on `GET /api/ai/providers`: Daybreak on a Codex/ChatGPT login,
 * CVP on a Claude login. See `docs/specs/subscription-cyber-access.md`.
 * Checked against `shared/orb-spec/fixtures/account-cyber-access.json`; the iOS
 * and Android mirrors use the same names and fixture. */
export type AccountCyberAccessKind = "daybreak" | "cvp";

export interface AccountCyberAccess {
  access: "none" | AccountCyberAccessKind;
  /** The access this account's provider can hold. */
  available: AccountCyberAccessKind;
  source?: "operator" | "detected" | null;
  updated_at?: string | null;
  /** Ordinary missions never use this account, not even as the last resort. */
  reserved?: boolean;
  /** Completion time of the Daybreak flow. The provider does not attest the MFA method here. */
  hardware_key_authenticated_at?: string | null;
}

export interface AccountCyberAccessView {
  /** False when the account's provider has no special access to mark. */
  offered: boolean;
  /** Text of the account badge, "" for none. */
  badge: string;
  title: string;
  on: boolean;
  /** How it was learned and what it changes, in one or two sentences. */
  detail: string;
  /** The account is kept only for missions that ask for the access. */
  reserved: boolean;
  /** Title of the reserve switch, "" when the account is not marked. */
  reserveTitle: string;
}

const labels: Record<AccountCyberAccessKind, string> = { daybreak: "Daybreak", cvp: "CVP" };

export const accountCyberAccessRule =
  "Kept for missions that ask for it; other missions use this account only when no other account is available.";

export const accountCyberAccessReservedRule =
  "Only missions that ask for it use this account; other missions never fall back to it.";

export function accountCyberAccessView(value: AccountCyberAccess | null | undefined): AccountCyberAccessView {
  const name = value ? labels[value.available] : undefined;
  if (!value || !name) return { offered: false, badge: "", title: "", on: false, detail: "", reserved: false, reserveTitle: "" };
  const title = `${name} access`;
  if (value.access !== value.available) {
    return { offered: true, badge: "", title, on: false,
      detail: `Turn on if this account has ${name}. Orb then keeps it for missions that ask for ${name} and uses your other accounts first.`,
      reserved: false, reserveTitle: "" };
  }
  const day = /^\d{4}-\d{2}-\d{2}/.exec(value.updated_at ?? "")?.[0];
  const learned = `${value.source === "detected" ? "Detected" : "Set manually"}${day ? ` on ${day}` : ""}.`;
  const reserved = value.reserved === true;
  return { offered: true, badge: name, title, on: true,
    detail: `${learned} ${reserved ? accountCyberAccessReservedRule : accountCyberAccessRule}`,
    reserved, reserveTitle: `Keep for ${name} missions` };
}
