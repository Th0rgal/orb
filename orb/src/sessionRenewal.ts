// Session renewal (docs/specs/session-refresh.md), loaded on first use so it stays off the
// startup bundle. `api.ts` owns the connection state; this module only renews it.
import {
  REQUEST_TIMEOUT_MS,
  browserRefreshCredential,
  connectionVersion,
  expireSession,
  getApiUrl,
  getJwt,
  storeRenewedSession,
  transportFetch,
} from "./api";
import { swallow } from "./log";
import { nativeInvoke } from "./native";

/** Renew once less than this much of the access token's 24 h lifetime is left. */
export const SESSION_RENEW_REMAINING_SEC = 12 * 3600;

/** `exp` (epoch seconds) of an `orb-jwt-v2:<user>:<role>:<epoch>:<exp>.<mac>` token. */
export function sessionTokenExpiry(token: string | null | undefined): number | null {
  const match = /^orb-jwt-v2[:~][^:~]*[:~][^:~]*[:~]\d+[:~](\d+)\./.exec(token ?? "");
  return match ? Number(match[1]) : null;
}

export function sessionNeedsRenewal(token: string | null | undefined, nowSec = Date.now() / 1000): boolean {
  const exp = sessionTokenExpiry(token);
  return exp !== null && exp - nowSec < SESSION_RENEW_REMAINING_SEC;
}

/** Browser-only sign-out: end the session on Core too (orb-locald does this on desktop). */
export function revokeBrowserRefreshCredential(refreshToken: string): void {
  void transportFetch("/api/auth/logout", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ refresh_token: refreshToken }),
  }).catch(swallow("api.logout"));
}

/**
 * `renewed`: a new access token is in place. `expired`: Core refused the refresh credential.
 * `none`: this session has no refresh credential (signed in before Core issued them).
 * `unavailable`: Core could not be reached; nothing changed, try later.
 */
export type SessionRenewal = "renewed" | "expired" | "none" | "unavailable";

let renewalInFlight: Promise<SessionRenewal> | null = null;

/** Renew the session that `staleJwt` belongs to. Concurrent callers share one renewal, and a
 * renewal for the same endpoint and user swaps the bearer only: no reset, no reconnect. */
export function renewSession(staleJwt: string | null = getJwt()): Promise<SessionRenewal> {
  if (!staleJwt) return Promise.resolve("none");
  if (getJwt() !== staleJwt) return Promise.resolve(getJwt() ? "renewed" : "expired");
  renewalInFlight ??= renewOnce(staleJwt).finally(() => { renewalInFlight = null; });
  return renewalInFlight;
}

async function renewOnce(staleJwt: string): Promise<SessionRenewal> {
  const url = getApiUrl();
  const version = connectionVersion();
  const stillCurrent = () => connectionVersion() === version && getApiUrl() === url && getJwt() === staleJwt;
  let token: string | undefined;
  let refreshToken: string | undefined;
  let outcome: SessionRenewal = "unavailable";
  try {
    const invoke = nativeInvoke();
    if (invoke) {
      const out = await invoke<{ token?: string; expired?: boolean; renewable?: boolean } | null>(
        "desktop_session_refresh", { api_url: url, token: staleJwt });
      token = out?.token;
      if (out?.expired) outcome = "expired";
      // No reply (an older orb-locald) or nothing saved to renew with.
      else if (!out || out.renewable === false) outcome = "none";
    } else {
      const saved = browserRefreshCredential();
      if (!saved) return "none";
      const res = await transportFetch("/api/auth/refresh", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ refresh_token: saved }),
      }, undefined, undefined, REQUEST_TIMEOUT_MS);
      if (res.status === 401) outcome = "expired";
      else if (res.ok) {
        const data = (await res.json()) as { token?: string; refresh_token?: string };
        token = data.token;
        refreshToken = data.refresh_token;
      }
    }
  } catch (error) {
    // An orb-locald without the command cannot renew; anything else is transient.
    return /unknown desktop command/i.test(String(error)) ? "none" : "unavailable";
  }
  if (!stillCurrent()) return getJwt() ? "renewed" : "expired";
  if (token) {
    storeRenewedSession(token, refreshToken);
    return "renewed";
  }
  return outcome;
}

/** Renew ahead of expiry: on a timer, when the window regains focus or visibility (wake from
 * sleep), and when the network returns. Returns a cleanup function. */
export function startSessionKeeper(intervalMs = 5 * 60_000): () => void {
  if (typeof window === "undefined") return () => {};
  const check = () => {
    const jwt = getJwt();
    if (!jwt || !sessionNeedsRenewal(jwt)) return;
    void renewSession(jwt).then((outcome) => {
      if (outcome === "expired" && getJwt() === jwt) expireSession();
    });
  };
  const onVisible = () => { if (!document.hidden) check(); };
  window.addEventListener("focus", check);
  window.addEventListener("online", check);
  document.addEventListener("visibilitychange", onVisible);
  const timer = setInterval(check, intervalMs);
  check();
  return () => {
    window.removeEventListener("focus", check);
    window.removeEventListener("online", check);
    document.removeEventListener("visibilitychange", onVisible);
    clearInterval(timer);
  };
}
