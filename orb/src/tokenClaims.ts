let cache: { token: string; claims: Record<string, unknown> | null } | null = null;

/**
 * Claims of a JWT-shaped session token, decoded once per token. Orb's own
 * `orb-jwt-v2:…` token has no JSON payload, so this is null for it. Decoding it
 * on every call threw and caught a SyntaxError per sidebar row, which made each
 * sync update expensive (docs/ui/page-hang-watchdog.md).
 */
export function tokenClaims(token: string | null | undefined): Record<string, unknown> | null {
  if (!token) return null;
  if (cache?.token === token) return cache.claims;
  let claims: Record<string, unknown> | null = null;
  try {
    const payload = token.split(".")[1];
    const value: unknown = payload ? JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/"))) : null;
    if (value && typeof value === "object" && !Array.isArray(value)) claims = value as Record<string, unknown>;
  } catch { /* not a JWT */ }
  cache = { token, claims };
  return claims;
}
