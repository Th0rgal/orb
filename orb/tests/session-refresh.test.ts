// docs/specs/session-refresh.md: the 1 Dec 2026 sign-out replayed. The desktop renews its
// Core session through orb-locald instead of signing out when the 24 h token expires.
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import * as core from "../src/api";
import * as renewal from "../src/sessionRenewal";

const api = { ...core, ...renewal } as typeof core & typeof renewal;

const T0 = 1_764_573_060; // 1 Dec 2026 07:11 UTC, the sign-in
const tokenAt = (exp: number, epoch = 1) => `orb-jwt-v2:u1:admin:${epoch}:${exp}.mac`;
const OLD = tokenAt(T0 + 86_400);
const NEW = tokenAt(T0 + 2 * 86_400 + 60);
const URL_ = "https://core.example";

type Invoke = (command: string, args?: Record<string, unknown>) => Promise<unknown>;
let invoke: ReturnType<typeof vi.fn<Invoke>>;
let refreshReply: () => unknown;

beforeEach(() => {
  localStorage.clear();
  refreshReply = () => ({ api_url: URL_, token: NEW, expires_at: T0 + 2 * 86_400 + 60 });
  invoke = vi.fn<Invoke>(async (command) => (command === "desktop_session_refresh" ? refreshReply() : undefined));
  (window as unknown as { __TAURI__: unknown }).__TAURI__ = { core: { invoke } };
});

afterEach(() => {
  delete (window as unknown as { __TAURI__?: unknown }).__TAURI__;
  api.clearConnection({ persist: false });
  vi.useRealTimers();
  vi.unstubAllGlobals();
  localStorage.clear();
});

function signedIn() {
  api.setConnection(URL_, OLD, { persist: false, username: "thomas" });
  return api;
}

/** Core: every request with the expired token is 401; the renewed token works. */
function coreAfterExpiry() {
  const fetcher = vi.fn(async (url: string, init?: RequestInit) => {
    const auth = (init?.headers as Record<string, string> | undefined)?.Authorization;
    if (auth !== `Bearer ${NEW}`) return new Response('{"error":"unauthorized"}', { status: 401 });
    return Response.json(new URL(url).pathname === "/api/auth/me" ? { authenticated: true } : { ok: true });
  });
  vi.stubGlobal("fetch", fetcher);
  return fetcher;
}

const calls = (command: string) => invoke.mock.calls.filter(([c]) => c === command);

it("renews transparently on the first request after 24 h asleep", async () => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime((T0 + 86_400 + 3_600) * 1000);
  signedIn();
  const version = api.connectionVersion();
  const fetcher = coreAfterExpiry();

  await expect(api.api("/api/control/missions")).resolves.toEqual({ ok: true });

  expect(calls("desktop_session_refresh")).toEqual([["desktop_session_refresh", { api_url: URL_, token: OLD }]]);
  expect(api.getJwt()).toBe(NEW);
  expect(api.isConnected()).toBe(true);
  expect(api.isSessionExpired()).toBe(false);
  expect(api.connectionVersion()).toBe(version); // a renewal resets nothing
  expect(calls("desktop_connection_save")).toEqual([]); // orb-locald already saved the renewal
  expect(fetcher.mock.calls.map(([u]) => new URL(u).pathname)).toEqual([
    "/api/control/missions", "/api/auth/me", "/api/auth/me", "/api/control/missions",
  ]);
});

it("concurrent 401s share one renewal", async () => {
  signedIn();
  coreAfterExpiry();
  await Promise.all([api.api("/a"), api.api("/b"), api.api("/api/auth/me")]);
  expect(calls("desktop_session_refresh")).toHaveLength(1);
  expect(api.getJwt()).toBe(NEW);
});

it("a refused renewal shows the expired state and keeps the API URL and username", async () => {
  refreshReply = () => ({ expired: true, api_url: URL_ });
  signedIn();
  coreAfterExpiry();

  await expect(api.api("/api/auth/me")).rejects.toThrow("Session expired — sign in again");

  expect(api.isSessionExpired()).toBe(true);
  expect(api.isConnected()).toBe(false);
  expect(api.getJwt()).toBeNull();
  expect(api.getApiUrl()).toBe(URL_);
  expect(api.lastUsername()).toBe("thomas");
  // orb-locald keeps {api_url, username}; the webview only asks it to drop this token,
  // and local missions stay bound to the endpoint for the next sign-in.
  await vi.waitFor(() => expect(calls("desktop_connection_save")).toEqual([
    ["desktop_connection_save", { connection: null, expected: { api_url: URL_, token: OLD } }],
  ]));
  expect(calls("local_origin_disconnect")).toEqual([]);

  api.setConnection(URL_, NEW, { persist: false });
  expect(api.isSessionExpired()).toBe(false);
});

it("a transient renewal failure keeps the session", async () => {
  refreshReply = () => { throw new Error("Could not reach Core to renew the session"); };
  signedIn();
  coreAfterExpiry();
  await expect(api.api("/api/auth/me")).rejects.toThrow("401");
  expect(api.getJwt()).toBe(OLD);
  expect(api.isSessionExpired()).toBe(false);
});

it("a provider 401 neither renews nor signs out", async () => {
  signedIn();
  vi.stubGlobal("fetch", vi.fn(async (url: string) => new URL(url).pathname === "/api/auth/me"
    ? Response.json({ authenticated: true })
    : new Response("Provider sign-in required", { status: 401 })));
  await expect(api.api("/api/providers/antigravity-models")).rejects.toThrow("Provider sign-in required");
  expect(calls("desktop_session_refresh")).toEqual([]);
  expect(api.getJwt()).toBe(OLD);
  expect(api.isConnected()).toBe(true);
});

it("renews ahead of expiry on the timer and on focus, not before half the lifetime", async () => {
  vi.useFakeTimers({ toFake: ["Date", "setInterval", "clearInterval"] });
  vi.setSystemTime((T0 + 3_600) * 1000); // 23 h left
  signedIn();
  vi.stubGlobal("fetch", vi.fn(async () => Response.json({})));
  const stop = api.startSessionKeeper(60_000);
  window.dispatchEvent(new Event("focus"));
  expect(calls("desktop_session_refresh")).toEqual([]);

  vi.setSystemTime((T0 + 13 * 3_600) * 1000); // 11 h left: the laptop woke up
  window.dispatchEvent(new Event("focus"));
  await vi.waitFor(() => expect(api.getJwt()).toBe(NEW));
  expect(calls("desktop_session_refresh")).toHaveLength(1);
  vi.advanceTimersByTime(60_000);
  expect(calls("desktop_session_refresh")).toHaveLength(1); // the new token has a full day
  stop();
});

it("reads expiry from the token and recognises a renewal of the same session", async () => {
  expect(api.sessionTokenExpiry(OLD)).toBe(T0 + 86_400);
  expect(api.sessionTokenExpiry(OLD.replaceAll(":", "~"))).toBe(T0 + 86_400);
  expect(api.sessionTokenExpiry("dev-mode")).toBeNull();
  expect(api.sessionNeedsRenewal(OLD, T0 + 12 * 3_600 + 1)).toBe(true);
  expect(api.sessionNeedsRenewal(OLD, T0 + 11 * 3_600)).toBe(false);
  expect(api.isRenewalOf(NEW, OLD)).toBe(true);
  expect(api.isRenewalOf(tokenAt(T0 + 9, 2), OLD)).toBe(false); // password change: new epoch
  expect(api.isRenewalOf(OLD, OLD)).toBe(false);
});

it("in a plain browser renews with the stored refresh credential and rotates it", async () => {
  delete (window as unknown as { __TAURI__?: unknown }).__TAURI__;
  api.setConnection(URL_, OLD, { refreshToken: "orb-rt-v1_a" });
  const fetcher = vi.fn(async (url: string, init?: RequestInit) => {
    const path = new URL(url).pathname;
    if (path === "/api/auth/refresh") {
      expect(JSON.parse(String(init?.body))).toEqual({ refresh_token: "orb-rt-v1_a" });
      return Response.json({ token: NEW, refresh_token: "orb-rt-v1_b" });
    }
    const auth = (init?.headers as Record<string, string> | undefined)?.Authorization;
    return auth === `Bearer ${NEW}` ? Response.json({ ok: true }) : new Response("", { status: 401 });
  });
  vi.stubGlobal("fetch", fetcher);
  await expect(api.api("/api/auth/me")).resolves.toEqual({ ok: true });
  expect(api.getJwt()).toBe(NEW);
  expect(localStorage.getItem("orb.refreshToken")).toBe("orb-rt-v1_b");
});
