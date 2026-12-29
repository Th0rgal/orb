import { confirmsSend } from "./sendReconciliation";
import { DEMO_API_URL, DEMO_JWT, isDemoMode } from "./demo/demoMode";
import { observeCoreMissionTitle } from "./renames";
import { shouldDisconnectOn401, type AuthErrorSource } from "./clientProjectionMerge";
import projectHistoryRules from "./projectHistoryRules.json";
import modelCatalogRules from "./modelSuccessors.json";
import { nativeInvoke } from "./native";
import { missionNode } from "./machines/nodes";
import { harnessRank, isHarness } from "./harnesses";
import { isArchivable, isArchived, isReopenable, isWorking } from "./missionStatus";
import { swallow } from "./log";
import { sharedRead, invalidateReads } from "./sharedReads";
import { cacheReset } from "./pageCache";
import type { ClientRunReceipt } from "./clientRuns";
import type { AccountCyberAccess } from "./accountCyberAccess";
import { createSignal } from "solid-js";
import { applyProjectRoster } from "./projectAppearance";
import { note, requestDone } from "./diagnostics";
import { noteObservedMissionQueueRevision, peekObservedMissionQueueRevision } from "./followupQueueState";
import {
  recordTransportFailure,
  recordTransportRecovery,
  recordTransportRttSample,
  resetNetworkHealth,
} from "./networkHealth";
import { clearPersistentCache } from "./persistentCache";
import {
  classifyClientRequestPriority,
  scheduleTransportRequest,
  type RequestPriority,
} from "./transportScheduler";
import {
  LOCAL_PLACEMENT_CLIENT_ID,
  allocatePlacementOpId,
  authoritativePlacement,
  btwParentId,
  commitAuthoritativePlacements,
  configureParentResolver,
  excludeBtwMissions,
  inProjectScope,
  isBtwMission,
  normalizeMissionFolder,
  partialList,
  resetMissionHierarchy,
  resolveLocalAckOpId,
  rollbackOptimisticPlacement,
  stageOptimisticPlacement,
  stickHierarchy,
  withHierarchy,
  type PlacementCommitItem,
} from "./missionHierarchy";
export {
  LOCAL_PLACEMENT_CLIENT_ID,
  allocatePlacementOpId,
  authoritativePlacement,
  btwParentId,
  commitAuthoritativePlacements,
  excludeBtwMissions,
  isBtwMission,
  normalizeMissionFolder,
  resolveLocalAckOpId,
  rollbackOptimisticPlacement,
  stageOptimisticPlacement,
  type PlacementCommitItem,
};

const URL_KEY = "orb.apiUrl";
const JWT_KEY = "orb.jwt";
const ORBCORE_URL = "https://orbcore.thomas.md";
/** The default Core origin for a fresh install (same as Android `DEFAULT_BASE_URL`). */
const DEFAULT_URL = ORBCORE_URL;
/** Cloudflare edge alias of the same instance; a failover candidate, never the default. */
const CLOUDFLARE_EDGE_URL = "https://agent-backend.thomas.md";
const KNOWN_DIRECT_URL = "https://agent-backend.nico-best-pc-ever.ovh";
const ENDPOINT_COOLDOWN_MS = 20_000;
const DELTA_CURSOR_OVERLAP_MS = 2_000;

export function getApiUrl(): string {
  if (isDemoMode()) return DEMO_API_URL;
  return localStorage.getItem(URL_KEY) ?? DEFAULT_URL;
}

/** Ordered candidate origins for Edge-diverse 3-way multi-path failover (mirrors Lean/Swift/Kotlin):
 * rotates across distinct network edges (`orbcore.thomas.md` -> Cloudflare Edge BBR `agent-backend.thomas.md` -> direct OVH `agent-backend.nico-best-pc-ever.ovh`). */
export function candidateApiUrls(primary = getApiUrl()): string[] {
  const clean = primary.trim().replace(/\/+$/, "");
  if (!clean) return [];
  const lower = clean.toLowerCase();
  if (lower === ORBCORE_URL) {
    return [clean, CLOUDFLARE_EDGE_URL, KNOWN_DIRECT_URL];
  }
  if (lower === KNOWN_DIRECT_URL) {
    return [clean, CLOUDFLARE_EDGE_URL, ORBCORE_URL];
  }
  if (lower === CLOUDFLARE_EDGE_URL) {
    return [clean, ORBCORE_URL, KNOWN_DIRECT_URL];
  }
  // Only the aliases above identify the same instance. Dev and custom hosts
  // must retain their own credentials and writes even when unreachable.
  return [clean];
}

let transportBridgeEnabled = false;
let bridgeTarget: string | null = null;
let bridgeBaseUrl: string | null = null;
let bridgeStreamUrls: string[] = [];
let bridgeStreamCursor = 0;
let bridgePending: Promise<string | null> | null = null;
const endpointCooldownUntil = new Map<string, number>();

export function resetTransportState() {
  bridgeTarget = null;
  bridgeBaseUrl = null;
  bridgeStreamUrls = [];
  bridgeStreamCursor = 0;
  bridgePending = null;
  endpointCooldownUntil.clear();
}

/** Enable or disable the Tauri loopback HTTP bridge (enabled by `restoreDesktopConnection`). */
export function setTransportBridgeEnabled(enabled: boolean): void {
  transportBridgeEnabled = enabled;
  if (!enabled) {
    bridgeTarget = null;
    bridgeBaseUrl = null;
    bridgeStreamUrls = [];
    bridgeStreamCursor = 0;
    bridgePending = null;
  }
}

export function orderedApiCandidates(primary = getApiUrl()): string[] {
  const list = candidateApiUrls(primary);
  if (list.length <= 1) return list;
  const now = Date.now();
  const healthy: string[] = [];
  const cooling: string[] = [];
  for (const url of list) {
    if ((endpointCooldownUntil.get(url) ?? 0) > now) cooling.push(url);
    else healthy.push(url);
  }
  return [...healthy, ...cooling];
}

type TransportBridgeInfo = {
  proxy_base_url?: string;
  stream_proxy_base_urls?: string[];
  configured_target?: string;
};

function applyTransportBridgeInfo(cleanTarget: string, info: TransportBridgeInfo | null | undefined): string | null {
  const proxy = typeof info?.proxy_base_url === "string" && info.proxy_base_url.startsWith("http://127.0.0.1:")
    ? info.proxy_base_url.replace(/\/+$/, "")
    : null;
  const streams = Array.isArray(info?.stream_proxy_base_urls)
    ? info.stream_proxy_base_urls
        .filter((u): u is string => typeof u === "string" && u.startsWith("http://127.0.0.1:"))
        .map((u) => u.replace(/\/+$/, ""))
    : [];
  bridgeTarget = cleanTarget;
  bridgeBaseUrl = proxy;
  bridgeStreamUrls = streams;
  return proxy;
}

/** Resolve the native loopback transport URL (`http://127.0.0.1:<port>/__orb_tx/<token>`)
 * when running inside Tauri desktop; returns `null` in web/test environments. */
export async function resolveTransportBase(apiUrl = getApiUrl()): Promise<string | null> {
  if (!transportBridgeEnabled) return null;
  const invoke = nativeInvoke();
  if (!invoke) return null;
  const clean = apiUrl.trim().replace(/\/+$/, "");
  if (!clean.toLowerCase().startsWith("https://")) return null;
  if (bridgeTarget === clean && bridgeBaseUrl) return bridgeBaseUrl;
  if (bridgePending && bridgeTarget === clean) return bridgePending;
  bridgeTarget = clean;
  const pending = invoke<TransportBridgeInfo>("transport_bridge_configure", { apiUrl: clean })
    .then((info) => (bridgeTarget === clean ? applyTransportBridgeInfo(clean, info) : null))
    .catch((error) => {
      note(`transport.bridge.error: ${error instanceof Error ? error.message : String(error)}`);
      if (bridgeTarget === clean) {
        bridgeBaseUrl = null;
        bridgeStreamUrls = [];
      }
      return null;
    })
    .finally(() => {
      if (bridgePending === pending) bridgePending = null;
    });
  bridgePending = pending;
  return pending;
}

export function isStreamingFetch(path: string, init?: RequestInit): boolean {
  if (path.startsWith("/api/control/stream") || path.includes("/context/stream")) return true;
  const accept = headerValue(init?.headers, "Accept");
  return typeof accept === "string" && accept.toLowerCase().includes("text/event-stream");
}

function pickBridgeUrl(streaming: boolean, fallback: string | null): string | null {
  if (streaming && bridgeStreamUrls.length > 0) {
    const idx = bridgeStreamCursor++ % bridgeStreamUrls.length;
    return bridgeStreamUrls[idx];
  }
  return fallback;
}

function withTargetHeader(init: RequestInit | undefined, target: string): RequestInit | undefined {
  if (!target.startsWith("https://")) return init;
  const headers = new Headers(init?.headers);
  if (!headers.has("X-Orb-Target")) headers.set("X-Orb-Target", target);
  return { ...(init ?? {}), headers };
}

function withPriorityHeader(init: RequestInit | undefined, priority: RequestPriority): RequestInit {
  if (!init?.headers) {
    return { ...(init ?? {}), headers: { "X-Orb-Priority": priority } };
  }
  if (init.headers instanceof Headers) {
    const next = new Headers(init.headers);
    if (!next.has("X-Orb-Priority")) next.set("X-Orb-Priority", priority);
    return { ...init, headers: next };
  }
  if (Array.isArray(init.headers)) {
    const has = init.headers.some(([k]) => k.toLowerCase() === "x-orb-priority");
    return has ? init : { ...init, headers: [...init.headers, ["X-Orb-Priority", priority]] };
  }
  const existing = headerValue(init.headers, "X-Orb-Priority");
  if (existing) return init;
  return {
    ...init,
    headers: {
      ...(init.headers as Record<string, string>),
      "X-Orb-Priority": priority,
    },
  };
}

function shouldSampleTransportRtt(methodRaw: string | undefined, path: string): boolean {
  const method = (methodRaw ?? "GET").trim().toUpperCase();
  if (method !== "GET" && method !== "HEAD" && method !== "OPTIONS") return false;
  const cleanPath = path.split("?")[0] ?? path;
  if (
    cleanPath === "/api/file-resources" ||
    cleanPath.endsWith("/inbox-digest") ||
    cleanPath.startsWith("/api/software") ||
    cleanPath.startsWith("/api/stats") ||
    cleanPath.startsWith("/api/resources/") ||
    cleanPath.startsWith("/api/usage") ||
    cleanPath.startsWith("/api/proxy-health") ||
    cleanPath.startsWith("/api/providers/antigravity-models") ||
    cleanPath.startsWith("/api/antigravity-models") ||
    cleanPath === "/api/ai/providers/usage" ||
    (cleanPath.startsWith("/api/ai/providers/") && cleanPath.endsWith("/usage"))
  ) {
    return false;
  }
  return true;
}

function isWorkerNodeProxyPath(path: string): boolean {
  const [cleanPath = path, query = ""] = path.split("?");
  if (
    cleanPath.startsWith("/api/providers/antigravity-models") ||
    cleanPath.startsWith("/api/antigravity-models")
  ) {
    return /(?:^|&)node_id=(?!core(?:&|$))[^&]+/.test(query);
  }
  return false;
}

function recordFetchTelemetry(
  res: Response,
  startedMs: number,
  fallbackOrigin?: string,
  methodRaw?: string,
  path = "",
): Response {
  const rttHeader = res.headers?.get?.("X-Orb-Transport-Rtt-Ms");
  const upstreamOrigin = res.headers?.get?.("X-Orb-Upstream-Origin") ?? fallbackOrigin ?? null;
  const parsedRtt = rttHeader ? Number(rttHeader) : NaN;
  const sampleMs =
    Number.isFinite(parsedRtt) && parsedRtt > 0
      ? parsedRtt
      : Math.max(1, Math.round(performance.now() - startedMs));
  if (res.status < 500 && res.status !== 429) {
    if (shouldSampleTransportRtt(methodRaw, path)) {
      recordTransportRttSample(sampleMs, upstreamOrigin);
    } else {
      recordTransportRecovery(upstreamOrigin);
    }
  } else if (
    res.status >= 500 &&
    !([502, 503, 504].includes(res.status) && isWorkerNodeProxyPath(path))
  ) {
    recordTransportFailure();
  }
  return res;
}

/** Perform `fetch` against `path` using the Tauri loopback transport when active
 * (eliminating `WKWebView` CORS preflights and DNS stalls), or ordered direct/fallback
 * origins synchronously when no native bridge is active. Long-lived SSE streams are
 * routed across sharded loopback stream ports so `WKWebView`'s 6-connection-per-origin
 * HTTP/1.1 limit never starves JSON/REST requests. */
export function transportFetch(
  path: string,
  init?: RequestInit,
  explicitBase?: string,
  explicitPriority?: RequestPriority,
  defaultWireTimeoutMs?: number,
): Promise<Response> {
  if (isDemoMode()) {
    return import("./demo/demoTransport").then((m) => m.handleDemoRequest(path, init));
  }
  const target = (explicitBase ?? getApiUrl()).trim().replace(/\/+$/, "");
  const streaming = isStreamingFetch(path, init);
  const rawPrio = headerValue(init?.headers, "X-Orb-Priority") as RequestPriority | undefined;
  const validExplicit =
    explicitPriority ??
    (rawPrio === "p0" || rawPrio === "p1" || rawPrio === "p2" ? rawPrio : undefined);
  const priority = classifyClientRequestPriority(init?.method, path, validExplicit);
  const runOnce = (effectivePriority: RequestPriority = priority): Promise<Response> => {
    const startedMs = performance.now();
    // Attach the default request deadline on wire dispatch rather than before
    // scheduler queueing so P2 requests paused behind a degraded link never
    // fire spurious RequestTimeoutError banners while waiting locally.
    const wireInit: RequestInit | undefined =
      !streaming && defaultWireTimeoutMs && defaultWireTimeoutMs > 0
        ? {
            ...(init ?? {}),
            signal: init?.signal
              ? (typeof AbortSignal.any === "function"
                  ? AbortSignal.any([init.signal, AbortSignal.timeout(defaultWireTimeoutMs)])
                  : init.signal)
              : AbortSignal.timeout(defaultWireTimeoutMs),
          }
        : init;
    if (transportBridgeEnabled && nativeInvoke()) {
      const targetInit = withTargetHeader(wireInit, target);
      const bridgeInit = streaming ? targetInit : withPriorityHeader(targetInit, effectivePriority);
      if (bridgeTarget === target && bridgeBaseUrl) {
        const chosen = pickBridgeUrl(streaming, bridgeBaseUrl)!;
        return fetch(`${chosen}${path}`, bridgeInit).then(
          (res) => recordFetchTelemetry(res, startedMs, undefined, init?.method, path),
          (err) => {
            if (!isAbortError(err)) recordTransportFailure();
            throw err;
          },
        );
      }
      return resolveTransportBase(target).then((proxy) => {
        const chosen = bridgeTarget === target ? pickBridgeUrl(streaming, proxy) : proxy;
        if (!chosen) return transportFetchDirect(target, path, wireInit);
        return fetch(`${chosen}${path}`, bridgeInit).then(
          (res) => recordFetchTelemetry(res, startedMs, undefined, init?.method, path),
          (err) => {
            if (!isAbortError(err)) recordTransportFailure();
            throw err;
          },
        );
      });
    }
    return transportFetchDirect(target, path, wireInit);
  };
  if (streaming) return runOnce();
  return scheduleTransportRequest(priority, init?.signal, runOnce, path);
}

function headerValue(headers: HeadersInit | undefined, name: string): string | undefined {
  if (!headers) return undefined;
  if (headers instanceof Headers) return headers.get(name) ?? undefined;
  if (Array.isArray(headers)) {
    const found = headers.find(([k]) => k.toLowerCase() === name.toLowerCase());
    return found?.[1];
  }
  const rec = headers as Record<string, string | undefined>;
  for (const [k, v] of Object.entries(rec)) {
    if (k.toLowerCase() === name.toLowerCase() && v) return v;
  }
  return undefined;
}

type ApiInit = RequestInit & { manualTransferRetry?: true };

export function withIdempotencyKey(init: ApiInit | undefined, key: string = crypto.randomUUID()): ApiInit {
  const existing = headerValue(init?.headers, "Idempotency-Key");
  if (existing) return init ?? {};
  return {
    ...(init ?? {}),
    headers: {
      ...((init?.headers as Record<string, string> | undefined) ?? {}),
      "Idempotency-Key": key,
    },
  };
}

async function transportFetchDirect(target: string, path: string, init?: RequestInit): Promise<Response> {
  const candidates = orderedApiCandidates(target);
  const method = (init?.method ?? "GET").toUpperCase();
  // Browser fetch() cannot distinguish pre-connect DNS/TCP errors from mid-flight
  // response drops (both surface as TypeError). Only safe reads walk multiple
  // origins inside a single call; writes cool down the failing origin so the
  // caller's own retry / outbox replays the same Idempotency-Key onto the next
  // healthy standby origin without multiplying attempts behind UI state machines.
  const safeMethod = method === "GET" || method === "HEAD";
  const attempts = safeMethod ? candidates.length : Math.min(candidates.length, 1);
  let lastError: unknown;
  for (let i = 0; i < attempts; i++) {
    const base = candidates[i];
    const isLast = i + 1 === attempts;
    const startedMs = performance.now();
    try {
      const res = await fetch(`${base}${path}`, init);
      if ([502, 503, 504].includes(res.status) && isWorkerNodeProxyPath(path)) {
        return res;
      }
      if (GATEWAY_STATUSES.includes(res.status)) {
        endpointCooldownUntil.set(base, Date.now() + ENDPOINT_COOLDOWN_MS);
        recordTransportFailure();
        if (safeMethod && !isLast) continue;
      } else if (res.status < 500) {
        endpointCooldownUntil.delete(base);
        recordFetchTelemetry(res, startedMs, base, method, path);
      }
      return res;
    } catch (err) {
      lastError = err;
      if (!isAbortError(err)) {
        endpointCooldownUntil.set(base, Date.now() + ENDPOINT_COOLDOWN_MS);
        recordTransportFailure();
      }
      if (isAbortError(err) || !safeMethod || isLast) throw err;
    }
  }
  throw lastError ?? new TypeError("Load failed");
}

export function setApiUrl(url: string) {
  if (isDemoMode()) return;
  const clean = url.trim().replace(/\/+$/, "");
  if (clean !== getApiUrl()) resetTransportState();
  quotaSafeStorage.setItem(URL_KEY, clean);
}

export function getJwt(): string | null {
  if (isDemoMode()) return DEMO_JWT;
  return localStorage.getItem(JWT_KEY);
}

// Session renewal (docs/specs/session-refresh.md). The refresh credential lives in
// orb-locald on desktop and only reaches localStorage in a plain browser.
const REFRESH_KEY = "orb.refreshToken";
const USERNAME_KEY = "orb.username";
import { orbJwtV2Identity, sessionScopeIdentity } from "./tokenClaims";
import { quotaSafeStorage } from "./storage";
/** True when `next` renews the session `prev` belongs to: same user, role and session epoch. */
export function isRenewalOf(next: string | null | undefined, prev: string | null | undefined): boolean {
  const a = orbJwtV2Identity(next);
  return !!a && a === orbJwtV2Identity(prev) && next !== prev;
}

/** Store a renewed session's credentials (the lazy `sessionRenewal` module calls this). */
export function storeRenewedSession(token: string, refreshToken?: string): void {
  if (refreshToken && !nativeInvoke()) quotaSafeStorage.setItem(REFRESH_KEY, refreshToken);
  quotaSafeStorage.setItem(JWT_KEY, token);
}

/** The browser-only refresh credential (desktop keeps it in orb-locald). */
export function browserRefreshCredential(): string | null {
  return nativeInvoke() ? null : localStorage.getItem(REFRESH_KEY);
}

/** Renewal code loads on first use, off the startup bundle. */
const sessionRenewal = () => import("./sessionRenewal");

/** The username of the last sign-in, to prefill the sign-in form. */
export function lastUsername(): string {
  return localStorage.getItem(USERNAME_KEY) ?? "";
}

/** Encode a session token for RFC 6455 `tchar` WebSocket subprotocol headers (`:` -> `~`). */
export function encodeWsJwtSubprotocol(token?: string | null): string | null {
  const clean = (token ?? "").trim();
  if (!clean) return null;
  return `jwt.${clean.replaceAll(":", "~")}`;
}

/** Redact any `jwt.` or `orb-jwt-` token fragment from WebSocket/connection error text. */
export function sanitizeWsErrorText(error: unknown): string {
  const raw = error instanceof Error ? error.message : String(error ?? "");
  return raw
    .replace(/jwt\.[^ "']*/g, "jwt.<redacted>")
    .replace(/orb-jwt-[A-Za-z0-9:._~-]+/g, "jwt.<redacted>");
}

const [connected, setConnected] = createSignal(!!getJwt());
export const isConnected = (): boolean => isDemoMode() || connected();
const [sessionExpired, setSessionExpired] = createSignal(false);
/** Core refused to renew the session: the sign-in form says so and keeps URL and username. */
export const isSessionExpired = sessionExpired;
export const [connectionVersion, bumpConnectionVersion] = createSignal(0);

let connectionSave = Promise.resolve();
let connectionSavesInFlight = 0;
export const isDesktopConnectionSaving = (): boolean => connectionSavesInFlight > 0;
type DesktopCredential = { api_url: string; token: string; username?: string; refresh_token?: string };
export const accountHandoff = () => !!nativeInvoke() && window.location.hash === "#account-settings";
function persistDesktopConnection(connection: DesktopCredential | null, expected?: DesktopCredential) {
  const invoke = nativeInvoke();
  if (!invoke) return Promise.resolve();
  connectionSavesInFlight++;
  const args = expected ? { connection, expected } : { connection };
  const write = connectionSave.then(() => invoke<void>("desktop_connection_save", args))
    .finally(() => { connectionSavesInFlight--; });
  connectionSave = write.catch(swallow("api.connectionSave"));
  return write;
}
export async function restoreDesktopConnection() {
  const invoke=nativeInvoke();
  if(!invoke)return;
  // Migrate an existing web-origin login before consulting the desktop store.
  if(!accountHandoff() && getJwt()){persistDesktopConnection({api_url:getApiUrl(),token:getJwt()!});return;}
  const saved=await invoke<{api_url?:string;token?:string;username?:string}|null>('desktop_connection_load').catch(()=>null);
  if(saved?.api_url&&saved?.token)setConnection(saved.api_url,saved.token,{persist:false});
  else if(accountHandoff())clearConnection({persist:false});
  else adoptSignedOutConnection(saved);
}

/** Single-IPC desktop cold-start bootstrap (`desktop_bootstrap`) consolidating
 * `desktop_connection_load`, `desktop_prefs_load`, and `transport_bridge_configure`,
 * with automatic fallback to individual RPCs on older daemons or test mocks. */
export async function bootstrapDesktopRuntime(): Promise<void> {
  const invoke = nativeInvoke();
  const { applyBootstrappedDesktopPrefs, initDesktopPrefs } = await import("./desktopPrefs");
  if (!invoke) {
    await initDesktopPrefs().catch(() => null);
    return;
  }
  try {
    const boot = await invoke<{
      connection?: { api_url?: string; token?: string; username?: string } | null;
      prefs?: unknown;
      transport?: TransportBridgeInfo;
    }>("desktop_bootstrap", getJwt() ? { apiUrl: getApiUrl() } : {});
    if (boot && typeof boot === "object" && ("connection" in boot || "prefs" in boot || "transport" in boot)) {
      const saved = boot.connection;
      const savedSameEndpoint = !!saved?.api_url && normalizeEndpointKey(saved.api_url) === normalizeEndpointKey();
      if (!accountHandoff() && getJwt() && savedSameEndpoint && saved?.token && saved.token !== getJwt()) {
        // orb-locald holds the newest session for this endpoint (it writes every renewal).
        setConnection(saved.api_url!, saved.token, { persist: false });
      } else if (!accountHandoff() && getJwt()) {
        persistDesktopConnection({ api_url: getApiUrl(), token: getJwt()! });
      } else if (saved?.api_url && saved?.token) {
        setConnection(saved.api_url, saved.token, { persist: false });
      } else if (accountHandoff()) {
        clearConnection({persist:false});
      } else {
        adoptSignedOutConnection(saved);
      }
      const prefsApplied = await applyBootstrappedDesktopPrefs(boot.prefs).catch(() => false);
      if (!prefsApplied) await initDesktopPrefs().catch(() => null);
      const cleanUrl = getApiUrl().trim().replace(/\/+$/, "");
      if (boot.transport && cleanUrl.toLowerCase().startsWith("https://") && boot.transport.configured_target === cleanUrl) {
        applyTransportBridgeInfo(cleanUrl, boot.transport);
      } else {
        await resolveTransportBase(cleanUrl).catch(() => null);
      }
      return;
    }
  } catch {
    // Fall back cleanly when `desktop_bootstrap` is unimplemented or mocked per-command.
  }
  await restoreDesktopConnection().catch(() => {
    console.warn("Orb could not restore the saved desktop connection");
  });
  await initDesktopPrefs().catch(() => null);
  await resolveTransportBase().catch(() => null);
}

function disconnectNativeSync(){
  const invoke=nativeInvoke();
  if(!invoke||!getJwt()||accountHandoff())return;
  void invoke("project_context_disconnect",{request:{endpoint:getApiUrl(),token:getJwt(),project:"disconnect"}}).catch(swallow("api.disconnect.projectContext"));
  void invoke("local_origin_disconnect",{connection:{api_url:getApiUrl(),token:getJwt()}}).catch(swallow("api.disconnect.localOrigin"));
}
/** A saved connection without a token (signed out or expired) still names the endpoint and user. */
function adoptSignedOutConnection(saved: { api_url?: string; token?: string; username?: string } | null | undefined): void {
  if (!saved?.api_url || saved.token || getJwt()) return;
  setApiUrl(saved.api_url);
  if (saved.username) quotaSafeStorage.setItem(USERNAME_KEY, saved.username);
}

type ConnectionOptions = { persist?: boolean; refreshToken?: string; username?: string };

function desktopCredential(url: string, token: string, options?: ConnectionOptions): DesktopCredential {
  return {
    api_url: url.trim().replace(/\/+$/, ""),
    token,
    ...(options?.username ? { username: options.username } : {}),
    ...(options?.refreshToken ? { refresh_token: options.refreshToken } : {}),
  };
}

export function setConnection(url: string, token: string, options?: ConnectionOptions): void | Promise<void> {
  if (isDemoMode()) return;
  if (options?.persist !== false && accountHandoff()) {
    return persistDesktopConnection(desktopCredential(url, token, options))
      .then(() => setConnection(url, token, { persist: false, username: options?.username }));
  }
  const hadJwt = !!getJwt();
  const changed = url.replace(/\/+$/,"")!==getApiUrl() || token!==getJwt();
  if (changed && url.replace(/\/+$/,"") === getApiUrl() && isRenewalOf(token, getJwt())) {
    // A renewed token for the same session swaps the bearer only (docs/specs/session-refresh.md).
    quotaSafeStorage.setItem(JWT_KEY, token);
    if (options?.username) quotaSafeStorage.setItem(USERNAME_KEY, options.username);
    if (!nativeInvoke() && options?.refreshToken) quotaSafeStorage.setItem(REFRESH_KEY, options.refreshToken);
    if(options?.persist!==false)persistDesktopConnection(desktopCredential(getApiUrl(), token, options));
    return;
  }
  if(hadJwt && changed && options?.persist !== false)disconnectNativeSync();
  if(changed){resetMissionHierarchy();ancestorCache.clear();if(hadJwt && !accountHandoff())void clearPersistentCache();resetCurrentUserState();}
  resetNetworkHealth();
  setApiUrl(url);
  quotaSafeStorage.setItem(JWT_KEY, token);
  if (options?.username) quotaSafeStorage.setItem(USERNAME_KEY, options.username);
  if (!nativeInvoke()) {
    if (options?.refreshToken) quotaSafeStorage.setItem(REFRESH_KEY, options.refreshToken);
    else if (changed) localStorage.removeItem(REFRESH_KEY);
  }
  setSessionExpired(false);
  setConnected(true);
  if(options?.persist!==false)persistDesktopConnection(desktopCredential(getApiUrl(), token, options));
  invalidateReads();
  catalogMemory.clear();
  cacheReset();
  bumpConnectionVersion(v => v + 1);
}

/**
 * Sign out (or, with `expired`, end a session Core refused to renew). The API URL and the
 * username stay; orb-locald keeps them in connection.json and never writes `null` there.
 * An expired session keeps local missions bound to this endpoint, ready for the next sign-in.
 */
export function clearConnection(options?: { persist?: boolean; expired?: boolean }): void | Promise<void> {
  if (isDemoMode()) return;
  const token = getJwt();
  const expected = token ? { api_url: getApiUrl(), token } : undefined;
  if (expected && options?.persist !== false && accountHandoff()) {
    return persistDesktopConnection(null, expected).then(() => {
      if (getApiUrl() === expected.api_url && getJwt() === expected.token) {
        clearConnection({ persist: false, expired: options?.expired });
      }
    });
  }
  if (options?.persist !== false && !options?.expired) {
    disconnectNativeSync();
    const refreshToken = browserRefreshCredential();
    if (refreshToken) void sessionRenewal().then((m) => m.revokeBrowserRefreshCredential(refreshToken)).catch(swallow("api.logout"));
  }
  localStorage.removeItem(REFRESH_KEY);
  resetMissionHierarchy();
  ancestorCache.clear();
  resetNetworkHealth();
  resetCurrentUserState();
  if (!accountHandoff()) void clearPersistentCache();
  const hadConnection = connected() || !!getJwt();
  localStorage.removeItem(JWT_KEY);
  try {
    for (let i = localStorage.length - 1; i >= 0; i--) {
      const k = localStorage.key(i);
      if (k && k.startsWith("orb.catalog:")) localStorage.removeItem(k);
    }
  } catch { /* ignore storage errors */ }
  if(options?.persist!==false && expected)persistDesktopConnection(null, expected);
  setConnected(false);
  catalogMemory.clear();
  if (!hadConnection) return;
  invalidateReads();
  cacheReset();
  bumpConnectionVersion(v => v + 1);
}

/** Enter "Session expired — sign in again": credentials go, the URL and username stay. */
export function expireSession(): void {
  setSessionExpired(true);
  // The account window does not own the saved connection (as before, it never persists a 401).
  if (getJwt()) void clearConnection({ expired: true, ...(accountHandoff() ? { persist: false } : {}) });
}

/**
 * Called after Core answered 401 to a request made with `staleJwt`. Checks Core's own session
 * (`/api/auth/me`, which renews once and ends the session only if renewal is refused), so a
 * provider's 401 never signs the user out. Returns true when a newer token is now in place
 * and the request may be retried once.
 */
export async function recoverSessionAfter401(staleJwt: string | null): Promise<boolean> {
  if (!staleJwt) return false;
  if (getJwt() === staleJwt) await api<AuthMeResponse>("/api/auth/me").catch(() => undefined);
  const current = getJwt();
  return !!current && current !== staleJwt;
}

export interface CurrentUser {
  id: string;
  username: string;
  role: "admin" | "member";
  unix_username: string | null;
  daily_spend_cap_cents: number | null;
  spent_today_cents: number;
}

export interface AuthCapabilities {
  can_manage_users: boolean;
  can_use_core_target: boolean;
  can_manage_global_providers: boolean;
}

export interface AuthStatusInfo {
  auth_mode: "disabled" | "single_tenant" | "multi_user" | string;
  password_source: "dashboard" | "environment" | "users" | "env" | "none" | string;
  password_changed_at?: string | null;
  dev_mode: boolean;
  auth_required?: boolean;
  authenticated?: boolean;
  user?: CurrentUser | null;
  capabilities?: AuthCapabilities | null;
}

export type AuthMeResponse = AuthStatusInfo;

const [currentUserSignal, setCurrentUserSignal] = createSignal<CurrentUser | null>(null);
const [authCapabilitiesSignal, setAuthCapabilitiesSignal] = createSignal<AuthCapabilities | null>(null);
const [authModeSignal, setAuthModeSignal] = createSignal<string>("single_tenant");
const [currentUserLoadingSignal, setCurrentUserLoadingSignal] = createSignal<boolean>(false);

export const currentUser = currentUserSignal;
export const authCapabilities = authCapabilitiesSignal;
export const authModeState = authModeSignal;
export const currentUserLoading = currentUserLoadingSignal;

export function resetCurrentUserState(nextAuthMode = "single_tenant"): void {
  setCurrentUserSignal(null);
  setAuthCapabilitiesSignal(null);
  setAuthModeSignal(nextAuthMode);
  setCurrentUserLoadingSignal(false);
}

export function applyAuthMeResponse(info: Partial<AuthMeResponse> | null | undefined): void {
  if (!info) {
    resetCurrentUserState();
    return;
  }
  const mode = typeof info.auth_mode === "string" && info.auth_mode ? info.auth_mode : "single_tenant";
  setAuthModeSignal(mode);
  if (info.user && typeof info.user.id === "string" && typeof info.user.username === "string") {
    const role = info.user.role === "member" ? "member" : "admin";
    setCurrentUserSignal({
      id: info.user.id,
      username: info.user.username,
      role,
      unix_username: typeof info.user.unix_username === "string" && info.user.unix_username ? info.user.unix_username : null,
      daily_spend_cap_cents:
        typeof info.user.daily_spend_cap_cents === "number" && Number.isFinite(info.user.daily_spend_cap_cents)
          ? info.user.daily_spend_cap_cents
          : null,
      spent_today_cents:
        typeof info.user.spent_today_cents === "number" && Number.isFinite(info.user.spent_today_cents)
          ? info.user.spent_today_cents
          : 0,
    });
  } else {
    setCurrentUserSignal(null);
  }
  if (info.capabilities && typeof info.capabilities === "object") {
    setAuthCapabilitiesSignal({
      can_manage_users: Boolean(info.capabilities.can_manage_users),
      can_use_core_target: Boolean(info.capabilities.can_use_core_target),
      can_manage_global_providers: Boolean(info.capabilities.can_manage_global_providers),
    });
  } else {
    setAuthCapabilitiesSignal(null);
  }
}

export function isAdminUser(): boolean {
  const u = currentUserSignal();
  if (u) return u.role === "admin";
  const caps = authCapabilitiesSignal();
  if (caps) return caps.can_manage_users;
  return authModeSignal() !== "multi_user";
}

let inflightAuthMe: { version: number; promise: Promise<AuthMeResponse | null> } | null = null;

export async function refreshCurrentUser(force = false): Promise<AuthMeResponse | null> {
  if (!isConnected()) {
    resetCurrentUserState();
    return null;
  }
  const version = connectionVersion();
  if (!force && inflightAuthMe && inflightAuthMe.version === version) {
    return inflightAuthMe.promise;
  }
  setCurrentUserLoadingSignal(true);
  let tracked: Promise<AuthMeResponse | null> | null = null;
  const promise = (async (): Promise<AuthMeResponse | null> => {
    try {
      const me = await api<AuthMeResponse>("/api/auth/me", force ? { method: "GET" } : undefined);
      if (version === connectionVersion()) applyAuthMeResponse(me);
      return me;
    } catch (err) {
      if (err instanceof ApiError && err.status === 404) {
        try {
          const st = await api<AuthStatusInfo>("/api/auth/status");
          if (version === connectionVersion()) applyAuthMeResponse(st);
          return st;
        } catch {
          // Legacy server without /api/auth/status
        }
      }
      return null;
    } finally {
      if (version === connectionVersion()) setCurrentUserLoadingSignal(false);
      if (tracked && inflightAuthMe?.promise === tracked) inflightAuthMe = null;
    }
  })();
  tracked = promise;
  inflightAuthMe = { version, promise };
  return promise;
}

export interface ServerHealthInfo {
  status?: string;
  version?: string;
  server_build?: string;
  build_id?: string;
  dev_mode?: boolean;
  auth_required?: boolean;
  auth_mode?: "disabled" | "single_tenant" | "multi_user" | string;
  github_enabled?: boolean;
  github_oauth_client_state?: boolean;
}

const serverBuildByEndpoint = new Map<string, string>();
const [serverBuildVersion, bumpServerBuildVersion] = createSignal(0);
export { serverBuildVersion };

function normalizeEndpointKey(url = getApiUrl()): string {
  return url.trim().replace(/\/+$/, "");
}

/** Deterministic 64-bit FNV-1a hash of an arbitrary string for WASM kernel `serverBuild` / IDs (`SM-24`, `SM-26`). */
export function hashStringU64(value: string): bigint {
  let hash = 0xcbf29ce484222325n;
  for (let i = 0; i < value.length; i++) {
    hash ^= BigInt(value.charCodeAt(i) & 0xffff);
    hash = (hash * 0x100000001b3n) & 0xffffffffffffffffn;
  }
  return hash === 0n ? 1n : hash;
}

/** Record an observed `server_build` / `version` token for an endpoint (`SM-26`). Returns `true` when it changed from a previously known build. */
export function recordServerBuild(build: string | null | undefined, endpoint = getApiUrl()): boolean {
  const cleanBuild = build?.trim();
  const key = normalizeEndpointKey(endpoint);
  if (!cleanBuild || !key) return false;
  const prev = serverBuildByEndpoint.get(key);
  if (prev === cleanBuild) return false;
  serverBuildByEndpoint.set(key, cleanBuild);
  bumpServerBuildVersion((v) => v + 1);
  if (prev !== undefined && typeof window !== "undefined") {
    window.dispatchEvent(new CustomEvent("orb:server-build-changed", { detail: { endpoint: key, previousBuild: prev, serverBuild: cleanBuild } }));
  }
  return prev !== undefined;
}

export function getServerBuild(endpoint = getApiUrl()): string | null {
  return serverBuildByEndpoint.get(normalizeEndpointKey(endpoint)) ?? null;
}

export function getServerBuildHash(endpoint = getApiUrl()): bigint {
  const b = getServerBuild(endpoint);
  return b ? hashStringU64(b) : 0n;
}

/** Scoped epoch key `(endpoint, server_build, connectionVersion)` for capability latches (`SM-26`). */
export function currentCapabilityEpochKey(endpoint = getApiUrl()): string {
  serverBuildVersion();
  const key = normalizeEndpointKey(endpoint);
  const build = serverBuildByEndpoint.get(key) ?? "";
  return `${connectionVersion()}|${key}|${build}`;
}

export async function probeHealth(baseUrl?: string, signal?: AbortSignal): Promise<ServerHealthInfo> {
  const target = baseUrl ?? getApiUrl();
  const res = await transportFetch(
    "/api/health",
    { method: "GET", signal: signal ?? AbortSignal.timeout(8_000) },
    baseUrl,
  );
  if (!res.ok) throw new Error(`Health check failed (${res.status})`);
  const headerBuild = res.headers?.get?.("x-orb-server-build") ?? res.headers?.get?.("x-orb-version");
  const info = (await res.json()) as ServerHealthInfo;
  recordServerBuild(info.server_build ?? info.build_id ?? headerBuild ?? info.version, target);
  return info;
}

export async function login(password: string, username?: string): Promise<void> {
  const cleanUser = username?.trim();
  const client = nativeInvoke() ? "desktop" : "web";
  const payload = cleanUser ? { password, username: cleanUser, client } : { password, client };
  const res = await transportFetch("/api/auth/login", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  if (!res.ok) {
    const text = (await res.text().catch(() => "")).trim();
    throw new Error(text || `Login failed (${res.status})`);
  }
  const data = (await res.json()) as { token?: string; refresh_token?: string; user?: { username?: string } };
  if (!data.token) throw new Error("Login response did not include a token");
  await setConnection(getApiUrl(), data.token, {
    refreshToken: data.refresh_token,
    username: data.user?.username ?? cleanUser,
  });
}

import { classifyConflictError, parseConflictCodeFromDetail } from "./conflictClassification";
export { classifyConflictError };

export class ApiError extends Error {
  public readonly conflictCode?: ConflictDispositionTag;
  constructor(public status: number, public detail: string) {
    super(`${status} ${detail}`.trim());
    this.conflictCode = status === 409 ? parseConflictCodeFromDetail(detail) : undefined;
  }
}

/** Best-effort parse of a structured core error body. */
export function errorBody(error: unknown): Record<string, unknown> | null {
  if (!(error instanceof ApiError)) return null;
  const text = error.detail.trim();
  if (!text.startsWith("{")) return null;
  try {
    const parsed = JSON.parse(text) as unknown;
    return parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

/** Typed `409 Conflict` classifications aligned with `OrbLocald.Spec.verifyLocalConflictDisposition` (`SM-23`, `SM-26`). */
export type ConflictDispositionTag =
  | "stopping"
  | "non_terminal_run"
  | "already_ended"
  | "moved"
  | "stale_receipt";

export interface ConflictClassification {
  tag: ConflictDispositionTag;
  /** `true` when transient (`stopping` / `non_terminal_run`); `false` when terminal (`already_ended` / `moved` / `stale_receipt`). */
  retryable: boolean;
}

export class InvalidApiResponseError extends Error {
  readonly streamReadFailed: boolean;
  constructor(path: string, options?: ErrorOptions & { streamReadFailed?: boolean }) {
    super(`Couldn’t read the server response for ${path}. Please retry; your draft is kept.`, options);
    this.streamReadFailed = options?.streamReadFailed === true;
  }
}

/** Default deadline of a request without its own signal. WebKit reports this
 * timeout as the same "AbortError: Fetch is aborted" as an explicit abort, so
 * every abort is logged with its reason (`noteAbort`). */
export const REQUEST_TIMEOUT_MS = 30_000;
/** Managed-VM cold boot + enrollment (`auto-managed:*` / `/api/managed-machines`)
 * is bounded on Core by a 360–480 s wall deadline (`src/managed/mod.rs`); keep
 * the desktop client deadline above Core's so provisioning never aborts early. */
export const MANAGED_PROVISION_TIMEOUT_MS = 540_000;
/** Core did not answer before the deadline. Still an abort for `isAbortError`
 * and `isTransientNetworkError`, so polls retry and keep what they show. */
export class RequestTimeoutError extends Error {
  override name = "TimeoutError";
  constructor() { super("The server is taking too long to answer. Please retry; nothing was lost."); }
}
export type AbortReason = "timeout" | "caller-timeout" | "caller-abort";
export function isAbortError(error: unknown): boolean {
  const name = (error as { name?: unknown } | null)?.name;
  return name === "AbortError" || name === "TimeoutError";
}
function abortReason(signal?: AbortSignal | null): AbortReason {
  if (!signal) return "timeout";
  return isAbortError(signal.reason) && (signal.reason as { name?: string }).name === "TimeoutError" ? "caller-timeout" : "caller-abort";
}
/** Why a request was aborted: the default deadline (no answer in time, e.g.
 * the network stalled) or the caller's own signal. Written to the
 * diagnostics log and, in development, the console. */
export function noteAbort(request: string, reason: AbortReason, ms: number): void {
  const entry = { request: request.slice(0, 160), reason, ms: Math.round(ms) };
  note("request-aborted", entry);
  if (import.meta.env?.DEV) console.warn("[orb] request aborted", entry);
}
const isFetchFailure = (error: unknown) => error instanceof TypeError && /load failed|failed to fetch|networkerror|network connection|internet connection|could not connect/i.test(error.message);

/** A failure that says nothing about the request itself: the connection
 * stalled, dropped or timed out, or a proxy answered for an unreachable Core.
 * Only idempotent operations may retry on it. */
export function isTransientNetworkError(error: unknown): boolean {
  if (error instanceof ApiError) return GATEWAY_STATUSES.includes(error.status);
  if (error instanceof InvalidApiResponseError) return true;
  if (isAbortError(error)) return true;
  return isFetchFailure(error);
}

/** What a refusal says to a person. A proxy page (nginx's `502 Bad Gateway`
 * while Core restarts) is markup, and orb-locald's `upstream_unreachable` is JSON:
 * neither is shown as is. */
export const plainErrorDetail = (text: string) =>
  /^\s*</.test(text) ? CORE_UNREACHABLE_DETAIL : upstreamUnreachableDetail(text) ?? text;
const GATEWAY_STATUSES = [502, 503, 504, 520, 521, 522, 523, 524];
/** The proxy answered because Core did not (restarting, or down). */
export const CORE_UNREACHABLE_DETAIL = "Orb is restarting or unreachable. Please retry; your draft is kept.";
const isCoreUnreachableDetail = (detail: string) => !detail || detail.startsWith("Orb is restarting or unreachable");

const UPSTREAM_REASONS: Record<string, string> = {
  timeout: "timed out", connection_refused: "refused the connection", dns_failed: "DNS failed",
  tls_failed: "TLS failed", connection_closed: "connection closed", connect_failed: "couldn’t connect",
};
/** orb-locald answers 502 `{"error":"upstream_unreachable",…}` when no edge reached Core,
 * after retrying for about 20 s (a deploy restarts Core). Every hosted edge fronts the same
 * Core, so this is the same restart as a proxy page: name the origin the user configured,
 * how many edges were tried, and the last failure. */
export function upstreamUnreachableDetail(text: string): string | null {
  if (!/upstream_(?:stream_)?unreachable/.test(text)) return null;
  let body: { error?: unknown; origin?: unknown; reason?: unknown; tried?: unknown };
  try { body = JSON.parse(text); } catch { return null; }
  if (body?.error !== "upstream_unreachable" && body?.error !== "upstream_stream_unreachable") return null;
  const host = typeof body.origin === "string" ? body.origin.replace(/^https?:\/\//, "").replace(/\/+$/, "") : "";
  const edges = Array.isArray(body.tried) ? body.tried.length : 0;
  const reason = typeof body.reason === "string" ? UPSTREAM_REASONS[body.reason] : undefined;
  const facts = [host, edges > 1 ? `${edges} routes tried` : "", reason ?? ""].filter(Boolean).join(", ");
  return `Orb is restarting or unreachable${facts ? ` (${facts})` : ""}. Please retry; your draft is kept.`;
}

export function api<T>(
  path: string,
  init?: ApiInit,
  explicitBase?: string,
  explicitPriority?: RequestPriority,
): Promise<T> {
  const mispositionedPrio =
    explicitPriority === undefined && (explicitBase === "p0" || explicitBase === "p1" || explicitBase === "p2")
      ? (explicitBase as RequestPriority)
      : undefined;
  const base = mispositionedPrio ? undefined : explicitBase;
  const prio = mispositionedPrio ?? explicitPriority;
  // Explicit signals/options retain independent cancellation semantics; keep
  // priority lanes isolated in `sharedRead` so a parked `p2` prefetch never
  // blocks a foreground `p1` reader for the same URL.
  if (!init && !base) {
    return sharedRead(`${connectionVersion()}:${getApiUrl()}:${prio ?? "default"}:${path}`, () =>
      apiRequest<T>(path, undefined, false, undefined, prio),
    );
  }
  if (
    init?.method &&
    init.method.toUpperCase() !== "GET" &&
    !path.startsWith("/api/usage-telemetry/events")
  ) {
    invalidateReads();
  }
  return apiRequest<T>(path, init, false, base, prio);
}
/** Like `api`, for endpoints that answer with plain text (e.g. Library save receipts). */
export function apiText(path: string, init?: RequestInit): Promise<string> {
  if (
    init?.method &&
    init.method.toUpperCase() !== "GET" &&
    !path.startsWith("/api/usage-telemetry/events")
  ) {
    invalidateReads();
  }
  return apiRequest<string>(path, init, true);
}
/** Like `api`, returning raw response bytes without UTF-8 replacement decoding. */
export function apiBytes(path: string, init?: RequestInit): Promise<Uint8Array> {
  return apiRequest<Uint8Array>(path, init, "bytes");
}
function redactDiagnosticPath(path: string): string {
  return path.replace(/([?&](?:q|query)=)[^&]*/gi, "$1[redacted]");
}

async function apiRequest<T>(
  path: string,
  init?: ApiInit,
  mode: boolean | "bytes" = false,
  explicitBase?: string,
  explicitPriority?: RequestPriority,
): Promise<T> {
  const from = performance.now(), label = `${init?.method?.toUpperCase() ?? "GET"} ${redactDiagnosticPath(path)}`;
  try {
    const result = await sendRequest<T>(path, init, mode, explicitBase, explicitPriority);
    requestDone(label, performance.now() - from, true);
    return mode ? result : stickMissionRows(path, result);
  } catch (error) {
    requestDone(label, performance.now() - from, false, error instanceof Error ? error.message : String(error));
    throw error;
  }
}
const isMissionRow = (row: unknown): row is Mission => !!row && typeof row === "object" && typeof (row as Mission).id === "string" &&
  typeof (row as Mission).status === "string" && ("title" in row || "tags" in row || "parent_mission_id" in row);
/** Every mission Core answers with passes the hierarchy boundary: links are
 * remembered and restored where a response omits them (sidebar-hierarchy.md). */
function stickMissionRows<T>(path: string, result: T): T {
  if (!path.startsWith("/api/control/missions") && !/^\/api\/projects\/[^/]+\/missions(?:$|\?)/.test(path)) return result;
  const observe = (row: Mission) => {
    observeCoreMissionTitle(row.id, row.title);
    return stickHierarchy(row);
  };
  if (Array.isArray(result)) return (result.some(isMissionRow) ? result.map(row => isMissionRow(row) ? observe(row) : row) : result) as T;
  return (isMissionRow(result) ? observe(result) : result) as T;
}
function isFastRetryableError(error: unknown, init?: RequestInit): boolean {
  const method = (init?.method ?? "GET").toUpperCase();
  if (method !== "GET" && method !== "HEAD") return false;
  if (init?.signal?.aborted) return false;
  if (error instanceof RequestTimeoutError || isAbortError(error)) return false;
  if (error instanceof InvalidApiResponseError) return error.streamReadFailed;
  // orb-locald already retried every edge for ~20 s before answering `upstream_unreachable`.
  return isFetchFailure(error);
}

async function sendRequest<T>(
  path: string,
  init?: ApiInit,
  mode: boolean | "bytes" = false,
  explicitBase?: string,
  explicitPriority?: RequestPriority,
): Promise<T> {
  try {
    return await sendRequestOnce<T>(path, init, mode, explicitBase, explicitPriority);
  } catch (error) {
    if (!isFastRetryableError(error, init)) throw error;
    const delayMs = 200 + Math.floor(Math.random() * 200);
    await new Promise((resolve) => setTimeout(resolve, delayMs));
    if (init?.signal?.aborted) throw error;
    return sendRequestOnce<T>(path, init, mode, explicitBase, explicitPriority);
  }
}

async function sendRequestOnce<T>(
  path: string,
  init?: ApiInit,
  mode: boolean | "bytes" = false,
  explicitBase?: string,
  explicitPriority?: RequestPriority,
  retried = false,
): Promise<T> {
  const version = connectionVersion();
  const jwt = getJwt();
  const headers: Record<string, string> = {
    ...(jwt ? { Authorization: `Bearer ${jwt}` } : {}),
    ...((init?.headers as Record<string, string> | undefined) ?? {}),
  };
  const started = performance.now();
  const { manualTransferRetry, ...wire } = init ?? {};
  let res: Response;
  try {
    res = await transportFetch(
      path,
      { ...wire, headers, ...(init?.signal ? { signal: init.signal } : {}) },
      explicitBase,
      explicitPriority,
      // A cold account VPN is allocated before the harness gets 40 seconds to emit
      // its URL. An init.signal alone would still race the normal 30s wire deadline.
      path === "/api/google-ai-plan/sign-in" && init?.method === "POST" ? 120_000 : REQUEST_TIMEOUT_MS,
    );
  } catch (error) {
    if (!isAbortError(error)) throw error;
    const reason = abortReason(init?.signal);
    noteAbort(`${init?.method?.toUpperCase() ?? "GET"} ${redactDiagnosticPath(path)}`, reason, performance.now() - started);
    // WebKit reports any timeout as "AbortError: Fetch is aborted". A
    // deadline gets plain words; a caller's own abort stays an AbortError.
    if (reason !== "caller-abort") throw new RequestTimeoutError();
    throw error;
  }
  if (res.status === 401) {
    const detail = (await res.text().catch(() => "")).trim();
    if (path === "/api/auth/change-password" && /current password/i.test(detail)) {
      throw new ApiError(401, detail);
    }
    const ownSession = jwt && connectionVersion() === version &&
      normalizeEndpointKey(explicitBase) === normalizeEndpointKey() &&
      headerValue(headers, "Authorization") === `Bearer ${jwt}`;
    if (ownSession) {
      // docs/specs/session-refresh.md: renew once, then retry once; only a refused renewal
      // ends the session, and it keeps the API URL and username.
      const authErrorSource: AuthErrorSource = path === "/api/auth/me" ? "coreSession" : "upstreamProvider";
      if (getJwt() === jwt && shouldDisconnectOn401(authErrorSource, path === "/api/auth/me")) {
        const outcome = await (await sessionRenewal()).renewSession(jwt);
        if ((outcome === "expired" || outcome === "none") && getJwt() === jwt) {
          expireSession();
          throw new ApiError(401, "Session expired — sign in again");
        }
      } else if (getJwt() === jwt) {
        // Providers can reject their own credentials while Core still accepts the session.
        // Concurrent requests share this identity check, which also guards account changes.
        await api<AuthMeResponse>("/api/auth/me").catch(() => undefined);
      }
      const current = getJwt();
      if (!retried && current && current !== jwt && connectionVersion() === version) {
        // A transfer can lose its picker or durable receipt during renewal.
        // Only its owner can recheck both before sending another mutation.
        if (manualTransferRetry) throw new Error("Session renewed. Retry the transfer.");
        return sendRequestOnce<T>(path, init, mode, explicitBase, explicitPriority, true);
      }
    }
    throw new ApiError(401, detail || "Unauthorized");
  }
  const observedBuildHeader = res.headers?.get?.("x-orb-server-build") ?? res.headers?.get?.("x-orb-version");
  if (observedBuildHeader && connectionVersion() === version) {
    recordServerBuild(observedBuildHeader, explicitBase ?? getApiUrl());
  }
  if (!res.ok) {
    const text = (await res.text().catch(() => "")).trim();
    throw new ApiError(res.status, plainErrorDetail(text));
  }
  if (mode === "bytes") {
    try {
      const bytes = new Uint8Array(await res.arrayBuffer());
      if (connectionVersion() !== version) throw new Error("The backend changed. Try again; your draft is kept.");
      return bytes as T;
    } catch (cause) {
      if (connectionVersion() !== version) throw new Error("The backend changed. Try again; your draft is kept.");
      if (isAbortError(cause)) {
        const reason = abortReason(init?.signal);
        noteAbort(`${init?.method?.toUpperCase() ?? "GET"} ${redactDiagnosticPath(path)}`, reason, performance.now() - started);
        if (reason !== "caller-abort") throw new RequestTimeoutError();
        throw cause;
      }
      recordTransportFailure();
      throw new InvalidApiResponseError(`${init?.method ?? "GET"} ${redactDiagnosticPath(path)}`, {
        cause,
        streamReadFailed: true,
      });
    }
  }
  let body: string;
  try {
    body = await res.text();
  } catch (cause) {
    if (connectionVersion() !== version) throw new Error("The backend changed. Try again; your draft is kept.");
    if (isAbortError(cause)) {
      const reason = abortReason(init?.signal);
      noteAbort(`${init?.method?.toUpperCase() ?? "GET"} ${redactDiagnosticPath(path)}`, reason, performance.now() - started);
      if (reason !== "caller-abort") throw new RequestTimeoutError();
      throw cause;
    }
    recordTransportFailure();
    throw new InvalidApiResponseError(`${init?.method ?? "GET"} ${redactDiagnosticPath(path)}`, {
      cause,
      streamReadFailed: true,
    });
  }
  if (connectionVersion() !== version) throw new Error("The backend changed. Try again; your draft is kept.");
  if (mode === true) return body as T;
  // Empty mutation receipts are valid for endpoints returning only a status.
  // A failed/invalid JSON read is not a successful response with no value.
  if (!body.trim() && init?.method && init.method.toUpperCase() !== "GET") return undefined as T;
  try {
    return JSON.parse(body) as T;
  } catch (cause) {
    throw new InvalidApiResponseError(`${init?.method ?? "GET"} ${path}`, { cause });
  }
}

export interface RemoteNodeView {
  launch_block?: string;
  resource_history?: { time: number; memory?: number | null; cpu?: number | null; gpu?: number | null }[];
  cpu_total?: number | null;
  mem_total_bytes?: number | null;
  mem_available_bytes?: number | null;
  disk_total_bytes?: number | null;
  disk_available_bytes?: number | null;
  disk_pressure_pinned?: boolean;
  disk_auto_admissible?: boolean | null;
  min_free_disk_bytes?: number | null;
  disk_reserved_bytes?: number | null;
  coding_identity?: { ready: boolean; github: boolean; signing: boolean; checked_at: number } | null;
  disk_reclaimable_bytes?: number | null;
  disk_reclaimed_bytes?: number | null;
  last_cleanup_epoch?: number | null;
  id: string;
  /** Human name for managed machines ("small-a"); `id` stays immutable. */
  display_name?: string | null;
  /** Managed VM ownership kind ("user" | "mission") when projected by Core. */
  owner_kind?: string | null;
  base_url: string;
  token_env: string;
  status: "online" | "degraded" | "offline" | "unknown" | string;
  labels: string[];
  version: string | null;
  capacity_total: number | null;
  capacity_available: number | null;
  active_jobs: number | null;
  queued_jobs: number | null;
  priority_jobs?: number | null;
  coordinator_capacity?: number | null;
  last_seen: string | null;
  error: string | null;
  cordoned: boolean;
  quarantined_harnesses?: string[];
  admin_only?: boolean;
  core_colocated?: boolean;
  /** Core relies on node behaviour this node does not report yet. */
  outdated?: boolean;
}

/**
 * Server-advertised typed remote launch support (`GET /api/remote-nodes`).
 * Absent on older backends, which only accept raw `remote_command` launches
 * that Orb never generates. `harnesses` are harness ids, not model ids; model
 * and provisioning validation stay server-owned on the typed create path.
 */
export interface RemoteLaunchCapability {
  typed?: boolean;
  harnesses?: string[];
  raw_command?: boolean;
  proxy_url_configured?: boolean;
  /** Harness ids that need the backend model proxy. Absent: claudecode and opencode only. */
  requires_proxy_harnesses?: string[];
  error_prefixes?: string[];
  /** Structured remote Goal support; absent means the client must refuse Goal. */
  goal_harnesses?: string[];
}

export interface ManagedComputeFleetSummary {
  enabled: boolean;
  boat_enabled?: boolean;
  default_subagent_target?: string;
  active_machines?: number;
  max_concurrent?: number | null;
}

export interface RemoteNodesResponse {
  enabled: boolean;
  nodes: RemoteNodeView[];
  remote_launch?: RemoteLaunchCapability | null;
  managed_compute?: ManagedComputeFleetSummary | null;
}

export interface CustomModelConfig {
  id: string;
  name?: string | null;
  context_limit?: number | null;
  output_limit?: number | null;
  rpm_limit?: number | null;
  tpm_limit?: number | null;
  max_concurrency?: number | null;
  /** Longest wait for the model's response head before the chain tries its next target. */
  first_byte_timeout_secs?: number | null;
}

export interface AIProvider {
  id: string;
  provider_type: string;
  provider_type_name: string;
  name: string;
  label?: string | null;
  base_url?: string | null;
  custom_models?: CustomModelConfig[] | null;
  rpm_limit?: number | null;
  max_concurrency?: number | null;
  enabled: boolean;
  globally_enabled?: boolean;
  user_enabled?: boolean;
  effective_enabled?: boolean;
  uses_oauth: boolean;
  has_api_key?: boolean;
  has_oauth?: boolean;
  /** "cli_proxy" when CLIProxyAPI owns the OAuth credential (reconnect via proxy login). */
  credential_owner?: "cli_proxy" | "sandboxed_sh";
  account_email?: string | null;
  /** Order among the provider's accounts: lower is tried first. */
  priority?: number;
  /** Exclude this account from concurrency spreading; use only when all non-reserve accounts are unavailable. */
  reserve_only?: boolean;
  /** Automatically redeem a banked subscription reset when all accounts hit a usage limit. */
  auto_reset_on_limit?: boolean;
  /** True when the caller added this shared account (members get its full credential-free view). */
  added_by_me?: boolean;
  /** Who added the account; shown to admins and to the member who added it. */
  created_by_user_id?: string | null;
  created_by_username?: string | null;
  /** Daybreak (Codex) or CVP (Claude) access of a subscription account; absent when not applicable. */
  cyber_access?: AccountCyberAccess | null;
  status: { type: string; reason?: string; message?: string };
}

export interface MissionHistoryEntry {
  id?: string;
  role: string;
  content: string;
}

/** Read-only remote execution evidence from the durable job ledger. */
export interface RemoteJob {
  job_id: string;
  node_id: string;
  phase: string;
  node_state?: string | null;
  forced?: boolean;
  exit_code?: number | null;
  error?: string | null;
  accepted_at?: string | null;
  heartbeat_at?: string | null;
  started_at?: string | null;
  finished_at?: string | null;
  observed_age_secs?: number | null;
  lease_state?: string | null;
  terminal_reason?: string | null;
}

export type CodexServiceTier = 'standard' | 'fast' | 'ultrafast';
export type QueueWait = { reason: "waiting_for_slot"; slots_used: number; slots_max: number; running_mission_ids: string[] };

export interface Mission {
  recovery?: { kind: "transient" | "background" | "quota" | "output_limit"; reason: string; resume_at: string; attempt: number; max_attempts: number } | null;
  scheduling?: { owner: "sandboxed"; durable: boolean; native_schedule_wakeup: boolean; native_cron: boolean; transport: "mcp" | "acp_mcp" | "local_command" | "unavailable" };
  continuation?: import("./continuations").ContinuationSummary | null;
  autonomous_decisions?: { question: string; chosen: string; reason: "timeout" | "afk"; timestamp: string }[];
  /** "provider/model" that last answered when `model_override` names a route such as builtin/smart. */
  served_model?: string | null;
  /** Authoritative pending direct children, including those absent from the sidebar. */
  live_children_count?: number;
  /** The mission that launched this one through the MCP, if any. */
  parent_mission_id?: string | null;
  /** Verified source of an isolated Hermes callback; presentation lineage only. */
  callback_parent_mission_id?: string | null;
  /** "hermes" when a controller created it; its controller session then follows. */
  origin?: string | null;
  origin_session_id?: string | null;
  execution_kind?: "hosted";
  cloud?: import("./cloudAgentApi").CloudExecution;
  local_sync_pending?: boolean;
  /** The desktop journal itself is still running this mission (not a status Core confirmed). */
  local_run_active?: boolean;
  local_sync_error?: string | null;
  local_sync_local_only?: boolean;
  machine_transfer?: import("./machineTransfer").TransferAction;
  working_directory?: string | null;
  id: string;
  /** Sidebar-only stand-in for a parent that is not loaded yet (never sent by Core). */
  orb_placeholder?: boolean;
  status: string;
  title: string | null;
  history: MissionHistoryEntry[];
  goal_mode?: boolean;
  goal_objective?: string | null;
  goal_iteration?: number;
  remote_node_id?: string | null;
  terminal_reason?: string | null;
  status_message?: string | null;
  execution?: { state?: string; terminal_reason?: string | null; generation?: number } | null;
  /** Core's run generation and row revision: the snapshot fence (missionSnapshot.ts). */
  run_generation?: number;
  state_revision?: number;
  remote_job?: RemoteJob | null;
  /** Set while a pending mission waits for Core to free a parallel slot. */
  queue_wait?: QueueWait | null;
  workspace_name?: string | null;
  workspace_id?: string | null;
  agent?: string | null;
  backend?: string;
  model_override?: string | null;
  /** Reasoning effort in force for the next turn. Absent means backend default. */
  model_effort?: string | null;
  permission_mode?: string | null;
  fast_mode?: boolean;
  service_tier?: CodexServiceTier;
  config_profile?: string | null;
  session_id?: string | null;
  project?: string | null;
  folder?: string;
  placement_revision?: number;
  authority_mode?: string | null;
  placement_kind?: string | null;
  superseded_by_mission_id?: string | null;
  lineage?: import("./missionTree").MissionLineage;
  track?: string | null;
  github_pr?: string | null;
  tags?: string[];
  first_viewed_at?: string | null;
  last_output_at?: string | null;
  metadata_updated_at?: string | null;
  owner_user_id?: string | null;
  owner_username?: string | null;
  viewer_role?: "owner" | "participant" | string | null;
  shared_with?: Array<{ user_id: string; username: string; created_at?: string }>;
  created_at: string;
  updated_at: string;
}

/** True when the signed-in user is viewing a mission owned by another user via an explicit share. */
export function isMissionParticipant(mission?: Pick<Mission, "viewer_role"> | null): boolean {
  return mission?.viewer_role === "participant";
}

import {
  hasTypedSuperseded,
  isClientPlacement,
  isMissionWriter,
  supersededSuccessorId,
} from "./missionTree";
export {
  hasTypedSuperseded,
  isClientPlacement,
  isMissionWriter,
  supersededSuccessorId,
};

export interface CreateMissionBody {
  cloud?: import("./cloudAgentApi").CloudSelection;
  supersedes_mission_id?: string;
  track?: string;
  github_pr?: string;
  writer?: boolean;
  workspace_id?: string;
  working_directory?: string;
  agent?: string;
  fast_mode?: boolean;
  service_tier?: CodexServiceTier;
  tags?: string[];
  idempotency_key?: string;
  title?: string;
  prompt?: string;
  remote_node_id?: string;
  managed_allow_24h_commitment?: boolean;
  managed_ttl_minutes?: number;
  /** Stable project identifier — groups the mission under the project. */
  project?: string;
  /** Normalized folder path inside the project ("" for project root). */
  folder?: string;
  /**
   * Harness id (claudecode, codex, opencode, grok, antigravity). Goal mode has no
   * dedicated create field: a prompt of the form `/goal <objective>` is what
   * makes the server persist `goal_mode` + `goal_objective` (control/goal.rs
   * `parse_goal_objective`).
   */
  backend?: string;
  /** Model id understood by that harness, e.g. claude-fable-5-2. */
  model_override?: string;
  model_effort?: string;
  permission_mode?: string;
  worktree_mode?: "local" | "worktree" | "auto";
  attachments?: MissionAttachment[];
  /** `"client"` records the mission and leaves execution to this Orb process. */
  placement?: "client";
}

export type MissionAttachmentKind = "file" | "folder" | "controller" | "context" | "path";
export interface MissionAttachment {
  kind: MissionAttachmentKind;
  path?: string;
}

export interface BackendInfo {
  native_plan?: boolean;
  id: string;
  name: string;
}

export interface BackendModelOption {
  value: string;
  label: string;
  description?: string;
  provider_id?: string;
}

/** Harness (backend) with the models it can run right now. */
export interface HarnessChoice {
  backend: BackendInfo;
  models: BackendModelOption[];
}

/** In-memory mirror of `orb.catalog:*` entries so synchronous hydration and
 * offline fallback still work when WebKit `localStorage` hits its 5 MB quota. */
const catalogMemory = new Map<string, unknown>();

function catalogStorageKey(path: string, token = getJwt()): string {
  let hash = 2166136261;
  for (const c of `${getApiUrl()}:${sessionScopeIdentity(token)}`) hash = Math.imul(hash ^ c.charCodeAt(0), 16777619);
  return `orb.catalog:${hash >>> 0}:${path}`;
}

function pruneStaleCatalogKeys(keepKey: string, path: string): void {
  if (isDemoMode()) return;
  const suffix = `:${path}`;
  try {
    for (let i = localStorage.length - 1; i >= 0; i--) {
      const k = localStorage.key(i);
      if (k && k !== keepKey && k.startsWith("orb.catalog:") && k.endsWith(suffix)) {
        localStorage.removeItem(k);
      }
    }
  } catch { /* ignore storage errors */ }
}

/** The last `/api/providers/backend-models` catalog this connection loaded (memory or the
 * offline cache), per harness, without a request. */
export function lastBackendModels(): Record<string, BackendModelOption[]> | undefined {
  const key = catalogStorageKey("/api/providers/backend-models");
  let value = catalogMemory.get(key);
  if (value === undefined) {
    try { const stored = localStorage.getItem(key); if (stored) value = JSON.parse(stored); } catch { /* no cache */ }
  }
  const backends = (value as { backends?: unknown } | undefined)?.backends;
  return backends && typeof backends === "object" ? backends as Record<string, BackendModelOption[]> : undefined;
}

/** Small read-only catalogs keep local launch available across offline restarts. */
async function cachedCatalog<T>(path:string, valid?: (value: unknown) => boolean, force = false, allowCachedFallback = true):Promise<T>{
 const version=connectionVersion(),token=getJwt();
 const key=catalogStorageKey(path,token);
 try{const value=await api<T>(path,force?{method:"GET"}:undefined);if(valid && !valid(value))throw new Error("Couldn’t load projects. The server returned an invalid response.");if(version===connectionVersion()){catalogMemory.set(key,value);if(!isDemoMode()){pruneStaleCatalogKeys(key,path);try{localStorage.setItem(key,JSON.stringify(value));}catch{}}}return value;}
 catch(error){
  if(!allowCachedFallback||version!==connectionVersion()||getJwt()!==token||error instanceof ApiError)throw error;
  if(catalogMemory.has(key)){const mem=catalogMemory.get(key);if(!valid || valid(mem))return mem as T;}
  const stored=localStorage.getItem(key);if(stored){try{const value=JSON.parse(stored);if(!valid || valid(value)){catalogMemory.set(key,value);return value as T;}}catch{}}
  throw error;
 }
}

async function listBackends(): Promise<BackendInfo[]> {
  const data = await cachedCatalog<BackendInfo[] | { backends?: BackendInfo[] }>("/api/backends");
  return Array.isArray(data) ? data : (data.backends ?? []);
}

export async function listBackendModels(): Promise<Record<string, BackendModelOption[]>> {
  const [data, chains] = await Promise.all([
    cachedCatalog<{ backends?: Record<string, BackendModelOption[]> }>("/api/providers/backend-models"),
    cachedCatalog<{id:string;name:string;is_default?:boolean}[]>("/api/model-routing/chains"),
  ]);
  // Route identity comes from the chain store, never provider display labels.
  // Invalid responses must not silently remove an installed harness.
  if (!Array.isArray(chains)) throw new Error("Invalid model routing catalog");
  const chainOptions: BackendModelOption[] = chains.map(chain => ({ value: chain.id, label: `Routing — ${chain.name}` }));
  const chainIds = new Set(chains.flatMap(chain => [chain.id, chain.id.replace(/^builtin\//, "")]));
  const directOpencode = (data.backends?.opencode ?? []).filter(
    opt => opt.value && !chainIds.has(opt.value) && !chainIds.has(opt.value.replace(/^builtin\//, "")) && !opt.label.startsWith("Routing — "),
  );
  const directPi = (data.backends?.pi ?? []).filter(
    opt => opt.value && !chainIds.has(opt.value) && !chainIds.has(opt.value.replace(/^builtin\//, "")) && !opt.label.startsWith("Routing — "),
  );
  return { ...data.backends, opencode: [...chainOptions, ...directOpencode], pi: [...chainOptions, ...directPi] };
}


export async function listHarnessChoices(): Promise<HarnessChoice[]> {
  const [backends, models] = await Promise.all([listBackends(), listBackendModels()]);
  return backends
    .filter((b) => isHarness(b.id) && (models[b.id]?.length ?? 0) > 0)
    .sort((a, b) => harnessRank(a.id) - harnessRank(b.id))
    .map((b) => ({ backend: b, models: models[b.id] ?? [] }));
}

/** "Claude (Subscription) — Claude Fable 5.1" → "Fable 5.1". */
export function shortModelLabel(label: string): string {
  const tail = label.includes("—") ? label.slice(label.lastIndexOf("—") + 1).trim() : label.trim();
  // "Claude Fable 5.1" → "Fable 5.1"; other vendors keep their family name.
  return tail.replace(/^Claude\s+/, "");
}

/** Provider/routing prefix before "—", used to group multi-provider model pickers. */
export function modelLabelGroup(label: string): string | undefined {
  const idx = label.indexOf("—");
  if (idx <= 0) return undefined;
  const head = label.slice(0, idx).trim();
  return head || undefined;
}

// Direct harness IDs and OpenCode provider-qualified IDs use the same catalog rules.
const modelSuccessors: Record<string, Record<string, string>> = modelCatalogRules.modelSuccessors;
const harnessProvider: Record<string, string> = modelCatalogRules.harnessProvider;

export function availableModelSuccessor(backend: string, value: string, models: BackendModelOption[], providerId?: string): string | undefined {
  const slash = value.indexOf("/");
  const namespace = slash < 0 ? "" : value.slice(0, slash + 1);
  const provider = (backend === "opencode" || backend === "pi") ? namespace.slice(0, -1) : harnessProvider[backend];
  if (!provider || (namespace && namespace !== provider + "/")) return;
  let current = value.slice(namespace.length);
  let best: string | undefined;
  for (let hop = 0; hop < 8; hop++) {
    const next = modelSuccessors[provider]?.[current];
    if (typeof next !== "string") break;
    current = next;
    const candidate = namespace + next;
    if (models.some(m => m.value === candidate && m.provider_id === providerId)) best = candidate;
  }
  return best;
}

const isGooglePlanModelId = (value?: string | null): boolean =>
  !!value && /^google-ai-(?:plan|ultra)\//.test(value.trim());

export function modelPickerItems(models: BackendModelOption[], backend: string): { id: string; label: string; description?: string; group?: string; searchOnly?: boolean }[] {
  const visible = models.filter(m => !availableModelSuccessor(backend, m.value, models, m.provider_id));
  const itemGroup = (m: BackendModelOption) =>
    isGooglePlanModelId(m.value) ? "Google AI Ultra" : modelLabelGroup(m.label);
  const groups = new Set(visible.map(itemGroup).filter((g): g is string => !!g));
  const showGroups = groups.size > 1;
  const routedHarness = backend === "opencode" || backend === "pi";
  const hasRoutingChains = routedHarness && groups.has("Routing");
  return visible.map(m => {
    const plan = isGooglePlanModelId(m.value);
    const group = itemGroup(m);
    const label = plan
      ? shortModelLabel(m.label).replace(/\s*·\s*Google AI Ultra plan$/i, "").trim()
      : shortModelLabel(m.label);
    return {
      id: m.value,
      label,
      ...(m.description ? { description: m.description } : {}),
      ...(showGroups && group ? { group } : {}),
      ...(hasRoutingChains && group !== "Routing" && !plan ? { searchOnly: true } : {}),
    };
  });
}

export async function getRemoteNodes(): Promise<RemoteNodesResponse> {
  return api("/api/remote-nodes");
}

/** Live-resize the job slot limit on a static remote runner node (`1..=256`) without restarting. */
export async function updateRemoteNodeCapacity(name: string, capacity: number): Promise<RemoteNodeView> {
  return api<RemoteNodeView>(`/api/nodes/${encodeURIComponent(name)}/capacity`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ capacity }),
  });
}

/** Cordon or uncordon a static remote runner node (`POST /api/nodes/:name/{cordon,uncordon}`). */
export async function setRemoteNodeCordoned(
  name: string,
  cordoned: boolean,
): Promise<{ node: string; cordoned: boolean; changed: boolean }> {
  return api(`/api/nodes/${encodeURIComponent(name)}/${cordoned ? "cordon" : "uncordon"}`, {
    method: "POST",
  });
}

/** A disabled account stays listed but is never chosen for a request. */
export async function setProviderEnabled(id: string, enabled: boolean): Promise<AIProvider> {
  return api<AIProvider>(`/api/ai/providers/${encodeURIComponent(id)}`, {
    method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ enabled }),
  });
}

/** Exclude an account from concurrency spreading so it stays untouched until all non-reserve accounts are unavailable. */
export async function setProviderReserveOnly(id: string, reserveOnly: boolean): Promise<AIProvider> {
  return api<AIProvider>(`/api/ai/providers/${encodeURIComponent(id)}`, {
    method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ reserve_only: reserveOnly }),
  });
}

/** Per-user preference for whether this globally configured provider account may be used for the caller's missions. */
export async function setProviderUserPreference(id: string, enabled: boolean): Promise<{ ok?: boolean; provider_id?: string; user_enabled?: boolean }> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/preference`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ enabled }),
  });
}

/** Record (or clear with "none") that a subscription account has Daybreak or CVP access. Admin only. */
/** Set an account's Daybreak/CVP mark. `reserved` (optional) keeps a marked account for missions
 *  that ask for the access; leaving it out keeps the saved choice. */
export async function setProviderCyberAccess(id: string, access: AccountCyberAccess["access"], reserved?: boolean): Promise<AccountCyberAccess> {
  return api<AccountCyberAccess>(`/api/ai/providers/${encodeURIComponent(id)}/cyber-access`, {
    method: "PUT", headers: { "Content-Type": "application/json" },
    body: JSON.stringify(reserved === undefined ? { access } : { access, reserved }),
  });
}

/** Toggle whether Core automatically redeems a banked subscription reset when all accounts hit a limit. */
export async function setProviderAutoResetOnLimit(id: string, autoResetOnLimit: boolean): Promise<AIProvider> {
  return api<AIProvider>(`/api/ai/providers/${encodeURIComponent(id)}`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ auto_reset_on_limit: autoResetOnLimit }),
  });
}

/** Set the order in which one provider's accounts are tried, first id first. */
export async function reorderProviders(ids: string[]): Promise<AIProvider[]> {
  return api<AIProvider[]>("/api/ai/providers/reorder", {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ ids }),
  });
}

function isAIProviderArray(value: unknown): value is AIProvider[] {
  return (
    Array.isArray(value) &&
    value.every(
      (item) =>
        !!item &&
        typeof item === "object" &&
        typeof (item as { id?: unknown }).id === "string" &&
        typeof (item as { provider_type?: unknown }).provider_type === "string",
    )
  );
}

export function peekCachedProviders(): AIProvider[] | null {
  if (!isConnected()) return null;
  try {
    const key = catalogStorageKey("/api/ai/providers");
    let parsed: unknown = null;
    if (catalogMemory.has(key)) {
      parsed = catalogMemory.get(key);
    } else {
      const raw = localStorage.getItem(key);
      if (!raw) return null;
      parsed = JSON.parse(raw);
      if (isAIProviderArray(parsed)) {
        catalogMemory.set(key, parsed);
      }
    }
    return isAIProviderArray(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export async function listProviders(
  signal?: AbortSignal,
  priority?: RequestPriority,
): Promise<AIProvider[]> {
  const version = connectionVersion();
  const token = getJwt();
  const data = await api<AIProvider[] | { providers?: AIProvider[] }>(
    "/api/ai/providers",
    signal ? { signal } : undefined,
    undefined,
    priority,
  );
  const list = Array.isArray(data) ? data : Array.isArray(data.providers) ? data.providers : [];
  if (version === connectionVersion() && token === getJwt() && isConnected() && isAIProviderArray(list)) {
    const key = catalogStorageKey("/api/ai/providers", token);
    catalogMemory.set(key, list);
    if (!isDemoMode()) {
      try { localStorage.setItem(key, JSON.stringify(list)); } catch { /* ignore storage errors */ }
    }
  }
  return list;
}

export interface SubscriptionResetGrant {
  id: string;
  label: string;
  clears?: string[];
  resets_left: number;
  expires_at?: number;
  usable_now: boolean;
  requires_limit: boolean;
  unavailable_reason?: string;
}

export interface SubscriptionResets {
  available_count: number;
  usable_now: boolean;
  grants?: SubscriptionResetGrant[];
  unavailable_reason?: string;
}

export interface ProviderUsage {
  subscription_resets?: SubscriptionResets;
  reset_redeemed?: boolean;
  woken_missions?: number;
  antigravity_plan?: string;
  antigravity_windows?: { label: string; used_percent: number; reset_at?: number }[];
  anthropic_model_windows?: { label: string; used_percent: number; reset_at?: number }[];
  muse_plan?: string;
  muse_5h_used_percent?: number;
  muse_5h_reset?: number;
  muse_weekly_used_percent?: number;
  muse_weekly_reset?: number;
  mistral_plan?: string;
  /** Core verified the Vibe account and its plan with Mistral. */
  mistral_verified?: boolean;
  mistral_monthly_used_percent?: number;
  mistral_monthly_reset?: number;
  /** Console session that reads the Vibe plan's monthly usage. */
  mistral_usage_session?: "connected" | "missing" | "expired";
  kimi_plan?: string;
  /** false when Kimi reports neither a plan nor a window: no active Kimi Code subscription. */
  kimi_subscription_active?: boolean;
  kimi_windows?: {label: string; used_percent?: number; reset_at?: number}[];
  kimi_5h_used_percent?: number;
  kimi_5h_reset?: number;
  kimi_weekly_used_percent?: number;
  kimi_weekly_reset?: number;
  xai_plan?: string;
  xai_credit_label?: string;
  xai_credit_used_percent?: number;
  xai_credit_remaining_percent?: number;
  xai_credit_reset?: number;
  xai_credit_window_seconds?: number;
  xai_on_demand_used?: number;
  xai_on_demand_cap?: number;
  xai_prepaid_usd?: number;
  provider_type: string;
  usage_note?: string;
  /** Google's page where the owner verifies an Antigravity account it refuses. */
  verification_url?: string;
  error?: string;
  status?: string;
  account_email?: string | null;
  account_name?: string | null;
  organization?: string | null;
  organization_id?: string | null;
  unified_status?: string;
  unified_reset?: number | string;
  unified_representative_claim?: string;
  unified_5h_utilization?: number;
  unified_5h_reset?: string;
  unified_5h_status?: string;
  unified_7d_utilization?: number;
  unified_7d_reset?: string;
  unified_7d_status?: string;
  requests_limit?: number;
  requests_remaining?: number;
  requests_reset?: string;
  tokens_limit?: number;
  tokens_remaining?: number;
  tokens_reset?: string;
  codex_plan_type?: string;
  codex_primary_used_percent?: number;
  codex_primary_reset_at?: number;
  codex_primary_window_minutes?: number;
  codex_primary_window_label?: string;
  codex_secondary_used_percent?: number;
  codex_secondary_reset_at?: number;
  codex_secondary_window_minutes?: number;
  codex_secondary_window_label?: string;
  minimax_interval_remaining_percent?: number;
  minimax_interval_reset?: number;
  minimax_weekly_remaining_percent?: number;
  minimax_weekly_reset?: number;
  model_usage?: Array<{
    model: string;
    interval_remaining_percent: number;
    weekly_remaining_percent: number;
    interval_reset: number;
    weekly_reset: number;
  }>;
  zai_5h_used_percent?: number;
  zai_5h_reset?: number;
  zai_weekly_used_percent?: number;
  zai_weekly_reset?: number;
  zai_plan?: string;
  zai_tokens_percentage?: number;
  zai_tokens_reset?: number;
  zai_mcp_percentage?: number;
  zai_mcp_reset?: number;
  stale?: boolean;
}

export async function getProviderUsage(
  id: string,
  force = false,
  priority?: RequestPriority,
): Promise<ProviderUsage> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/usage${force ? "?force=true" : ""}`, undefined, undefined, priority);
}

/** Redeem a banked subscription usage-limit reset on an Anthropic or OpenAI account. */
export async function resetProviderUsage(id: string, opts?: { idempotencyKey?: string; grantId?: string }): Promise<ProviderUsage> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/reset-usage`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      idempotency_key: opts?.idempotencyKey,
      grant_id: opts?.grantId,
    }),
  });
}

/** "Check again" after verifying an Antigravity account with Google. */
export async function recheckAntigravity(id: string): Promise<ProviderUsage> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/antigravity/recheck`, { method: "POST" });
}

/** Connect the Mistral console session that reads the monthly Vibe usage. */
export async function setMistralUsageSession(id: string, cookie: string): Promise<ProviderUsage> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/mistral-usage-session`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ cookie }),
  });
}

export async function clearMistralUsageSession(id: string): Promise<ProviderUsage> {
  return api(`/api/ai/providers/${encodeURIComponent(id)}/mistral-usage-session`, { method: "DELETE" });
}

export async function getAllProviderUsage(priority?: RequestPriority): Promise<Record<string, ProviderUsage>> {
  const data = await api<{ entries?: Record<string, ProviderUsage> }>("/api/ai/providers/usage", undefined, undefined, priority);
  return data.entries ?? {};
}

export type CliProxyLoginStatus = "pending" | "completing" | "completed" | "failed";

export interface CliProxyLoginStart {
  session_id: string;
  auth_url: string;
  flow?: "redirect" | "device" | "code";
  instructions?: string;
}

export interface CliProxyLoginState {
  status: CliProxyLoginStatus;
  auth_url?: string;
  message?: string;
}

export async function startSubscriptionLogin(
  provider: string,
  providerId?: string,
  opts?: { hardwareKey?: boolean; markDaybreak?: boolean },
): Promise<CliProxyLoginStart> {
  return api(`/api/ai/providers/${provider === "mistral" ? "mistral-login" : "cli-proxy-login"}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      provider,
      provider_id: providerId,
      ...(opts?.hardwareKey ? { hardware_key: true } : {}),
      ...(opts?.markDaybreak ? { mark_daybreak: true } : {}),
    }),
  });
}

export async function cancelSubscriptionLogin(sessionId: string): Promise<void> {
  await api(`/api/ai/providers/${sessionId.startsWith("mistral-") ? "mistral-login" : "cli-proxy-login"}/${encodeURIComponent(sessionId)}`, { method: "DELETE" });
}

export async function getSubscriptionLogin(sessionId: string): Promise<CliProxyLoginState> {
  return api(`/api/ai/providers/${sessionId.startsWith("mistral-") ? "mistral-login" : "cli-proxy-login"}/${encodeURIComponent(sessionId)}`);
}

export async function submitCliProxyLoginCallback(sessionId: string, url: string): Promise<CliProxyLoginState> {
  return api(`/api/ai/providers/cli-proxy-login/${sessionId}/callback`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ url }),
  });
}

/** Open a URL in the system browser (tauri shell when native, tab in dev). */
export async function openExternalUrl(url: string): Promise<void> {
  const invoke = nativeInvoke();
  if (!/^(https?:\/\/|mailto:)/i.test(url)) return;
  if (!invoke || /^mailto:/i.test(url)) {
    window.open(url, "_blank", "noopener,noreferrer");
    return;
  }
  const key = "external-link";
  try {
    await invoke("open_url", { url });
  } catch {
    const { notify, notifyCopied } = await import("./toast");
    const { copyText } = await import("./clipboard");
    notify({ key, kind: "error", title: "Couldn’t open the link in your browser",
      actions: [
        { label: "Copy link", run: async () => {
          try { await copyText(url); notifyCopied("Link"); }
          catch { notify({ kind: "error", title: "Couldn’t copy the link" }); }
        } },
        { label: "Retry", primary: true, run: () => openExternalUrl(url) },
      ] });
    return;
  }
  // An existing browser on another workspace may accept a tab without taking focus.
  const { notify } = await import("./toast");
  notify({ key, kind: "info", title: "Sent link to browser", timeout: 1800 });
}

export interface ProjectSummary {
  controller_mission_id?: string | null;
  board_updated_at?: string | null;
  slug: string;
  title?: string | null;
  objective?: string | null;
  status: string;
  updated_at: string;
  /** Palette name, `null` for none; absent on a backend that does not store colors. */
  color?: string | null;
}

export interface ProjectFileEntry {
  name: string;
  kind: "dir" | "file";
  size?: number;
  modified?: string;
}

/** Create (or update) a project record on the core. Slug: lowercase, dashes. */
export async function createProject(body: { slug: string; title?: string; objective?: string }): Promise<ProjectSummary> {
  const created = await api<ProjectSummary>("/api/projects", {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  archivedSlugs.delete(body.slug);
  const record: ProjectSummary = {
    slug: created?.slug || body.slug,
    title: created?.title ?? body.title ?? body.slug,
    objective: created?.objective ?? body.objective ?? null,
    status: created?.status ?? "active",
    updated_at: created?.updated_at ?? new Date().toISOString(),
    color: created?.color ?? null,
  };
  try {
    const key = catalogStorageKey("/api/projects");
    const raw = localStorage.getItem(key);
    if (raw) {
      const parsed = JSON.parse(raw) as { projects?: ProjectSummary[] };
      if (parsed && Array.isArray(parsed.projects)) {
        const idx = parsed.projects.findIndex((p) => p.slug === record.slug);
        if (idx >= 0) parsed.projects[idx] = { ...parsed.projects[idx], ...record };
        else parsed.projects.push(record);
        localStorage.setItem(key, JSON.stringify(parsed));
      }
    }
  } catch { /* ignore storage errors */ }
  return record;
}

/** Display-name rename: same slug, new title. */
export const updateProject = createProject;

const archivedSlugs = new Set<string>();

/** Retire a project from the live roster without deleting its conversations. */
export async function retireProject(slug: string, action: "archive" | "delete"): Promise<void> {
  archivedSlugs.add(slug);
  try {
    await api(`/api/projects/${encodeURIComponent(slug)}/action`, withIdempotencyKey({
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ action }),
    }));
  } catch (e) {
    archivedSlugs.delete(slug);
    throw e;
  }
}

export function peekCachedProjects(): ProjectSummary[] | null {
  if (!isConnected()) return null;
  try {
    const key = catalogStorageKey("/api/projects");
    let parsed: { projects?: unknown } | null = null;
    if (catalogMemory.has(key)) {
      parsed = catalogMemory.get(key) as { projects?: unknown };
    } else {
      const raw = localStorage.getItem(key);
      if (!raw) return null;
      parsed = JSON.parse(raw) as { projects?: unknown };
      if (parsed && typeof parsed === "object" && Array.isArray(parsed.projects)) {
        catalogMemory.set(key, parsed);
      }
    }
    if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.projects)) return null;
    if (!parsed.projects.every((p) => !!p && typeof p === "object" && typeof (p as { slug?: unknown }).slug === "string")) {
      return null;
    }
    return (parsed.projects as ProjectSummary[]).filter(
      (p) => p.status !== "archived" && p.status !== "deleted" && !archivedSlugs.has(p.slug),
    );
  } catch {
    return null;
  }
}

export async function listProjects(force = false, allowCachedFallback = true): Promise<ProjectSummary[]> {
  const fetchedAt = Date.now(), url = getApiUrl();
  const data = await cachedCatalog<{ projects: ProjectSummary[] }>("/api/projects",
    value => !!value && typeof value === "object" && Array.isArray((value as {projects?: unknown}).projects)
      && (value as {projects: unknown[]}).projects.every(project => !!project && typeof project === "object" && typeof (project as {slug?: unknown}).slug === "string"),
    force, allowCachedFallback);
  // Colors ride on the roster; applying them never fails the list.
  try { void applyProjectRoster(data.projects ?? [], fetchedAt, url).catch(swallow("api.projectRoster")); } catch { /* keep the local colors */ }
  return (data.projects ?? []).filter(
    (p) => p.status !== "archived" && p.status !== "deleted" && !archivedSlugs.has(p.slug),
  );
}

/** Optional project board contract; older Core versions return 404 or omit fields. */
export interface ProjectBoard {
  text: string;
  updated_at: string | null;
  updated_by_mission_id: string | null;
  controller_mission_id: string | null;
}

async function optionalProjectApi<T>(path: string, init?: RequestInit): Promise<T | null> {
  try { return await api<T>(path, init); }
  catch (error) { if (error instanceof ApiError && error.status === 404) return null; throw error; }
}

export async function getProject(slug: string): Promise<ProjectSummary | null> {
  const project = await optionalProjectApi<ProjectSummary>(`/api/projects/${encodeURIComponent(slug)}`);
  return project && Object.prototype.hasOwnProperty.call(project, "controller_mission_id") ? project : null;
}

export async function getProjectBoard(slug: string): Promise<ProjectBoard | null> {
  const board = await optionalProjectApi<ProjectBoard>(`/api/projects/${encodeURIComponent(slug)}/board`);
  return board && typeof board.text === "string" ? board : null;
}

export interface MissionBoard {
  mission_id: string;
  text: string;
  updated_at: string | null;
  updated_by_mission_id: string | null;
  text_sha256: string;
}
export interface MissionBoardSummary {
  mission_id: string;
  title: string;
  status: string;
  parent_mission_id: string | null;
  updated_at: string;
  bytes: number;
  text_sha256: string;
}
export interface ProjectBoards { project: string; boards: MissionBoardSummary[] }

/** null means the route is absent on an older Core; authorization errors stay errors. */
export function getMissionBoard(id: string): Promise<MissionBoard | null> {
  return optionalProjectApi<MissionBoard>(`/api/control/missions/${encodeURIComponent(id)}/board`);
}
export function getProjectBoards(slug: string, all = false): Promise<ProjectBoards | null> {
  return optionalProjectApi<ProjectBoards>(`/api/projects/${encodeURIComponent(slug)}/boards${all ? "?all=true" : ""}`);
}

export async function setProjectControllerMission(slug: string, missionId: string | null): Promise<boolean> {
  // The write contract does not require a response body (Core may return 204).
  const result = await optionalProjectApi<unknown>(`/api/projects/${encodeURIComponent(slug)}/controller-mission`, {
    method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ mission_id: missionId }),
  });
  return result !== null;
}

/** Bumped after a project is created so every list re-fetches. */
const [projectsVersion, setProjectsVersion] = createSignal(0);
export { projectsVersion };
export const bumpProjects = () => setProjectsVersion((v) => v + 1);

/** "Pareto Credit Vault" → "pareto-credit-vault". */
export function slugify(title: string): string {
  return title
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 64);
}

/** Last known copy of each parent fetched by id, so a transient failure never
 * drops an existing parent and turns its workers into roots. */
const ancestorCache = new Map<string, {row: Mission; at: number}>();
const missingAncestorCache = new Map<string, number>();
/** Parents that fell off the activity-ordered page are, by construction, not
 * recently active: reuse a fetched copy for a while instead of re-reading
 * every missing parent on each sidebar poll (12 parents meant ~2 req/s). */
export const ANCESTOR_TTL_MS = 60_000;
const MISSING_ANCESTOR_TTL_MS = 5 * 60_000;
/** Keep `ancestorCache` synchronized with authoritative placement changes so
 * `fetchAncestor` never serves a stale pre-move parent copy within its TTL. */
export function applyAncestorCachePlacements(moves: readonly PlacementCommitItem[]): void {
  for (const item of moves) {
    const cached = ancestorCache.get(item.mission_id);
    if (!cached) continue;
    cached.row = {
      ...cached.row,
      project: item.project,
      folder: normalizeMissionFolder(item.folder),
      placement_revision: item.placement_revision,
    };
  }
}

async function fetchAncestor(id: string): Promise<Mission | null> {
  const missingAt = missingAncestorCache.get(id);
  if (missingAt !== undefined && Date.now() - missingAt < MISSING_ANCESTOR_TTL_MS) return null;
  const cached = ancestorCache.get(id);
  if (cached && Date.now() - cached.at < ANCESTOR_TTL_MS) return withHierarchy(cached.row);
  try { const row = await api<Mission>(`/api/control/missions/${encodeURIComponent(id)}?include_history=false`); missingAncestorCache.delete(id); ancestorCache.set(id, {row, at: Date.now()}); return row; }
  catch (error) { if (error instanceof ApiError && error.status === 404) { ancestorCache.delete(id); missingAncestorCache.set(id, Date.now()); return null; } return cached ? withHierarchy(cached.row) : null; }
}
// The sidebar's parent resolver: null only when Core says the parent is gone.
configureParentResolver(async id => {
  const missingAt = missingAncestorCache.get(id);
  if (missingAt !== undefined && Date.now() - missingAt < MISSING_ANCESTOR_TTL_MS) return null;
  try { const row = await api<Mission>(`/api/control/missions/${encodeURIComponent(id)}?include_history=false`); missingAncestorCache.delete(id); return row; }
  catch (error) { if (error instanceof ApiError && error.status === 404) { ancestorCache.delete(id); missingAncestorCache.set(id, Date.now()); return null; } throw error; }
});
/** Pages are ordered by recent activity: add parents that fell off the page. */
async function includeAncestors(rows: Mission[], project?: string): Promise<Mission[]> {
  const { withAncestors } = await import("./missionTree");
  // Walk ancestors across projects so sticky hierarchy observes cross-project /btw
  // roots; a non-/btw parent filed in another project is still listed there, not here.
  const all = await withAncestors(rows, fetchAncestor);
  if (project === undefined) return all;
  const ownIds = new Set(rows.map(r => r.id));
  return all.map(stickHierarchy).filter(row => inProjectScope(row, project, ownIds.has(row.id)));
}

/** Core applies the open-work budget independently to each folder. */
async function projectRows(slug: string, priority?: RequestPriority): Promise<Mission[]> {
  const project = encodeURIComponent(slug);
  return api<Mission[]>(`/api/control/missions?project=${project}&limit=${projectHistoryRules.pageSize}&sidebar=true`, undefined, undefined, priority);
}
function checkMissionRead(version: number): void {
  if (version !== connectionVersion()) throw new Error("The backend changed. Try again; your draft is kept.");
}

/** Missions tagged with this project (exact slug match on the backend). */
export async function listProjectMissions(slug: string, opts?: { background?: boolean }): Promise<Mission[]> {
  const version = connectionVersion();
  const origins = await import("./localOrigins");
  checkMissionRead(version);
  const observedAt = origins.observe();
  const remotePromise = projectRows(slug, opts?.background ? "p2" : undefined).then(rows => includeAncestors(rows, slug));
  remotePromise.catch(() => {});
  const local = excludeBtwMissions(await origins.localOrigins()).filter(m => m.project === slug);
  try {
    const remote = await remotePromise;
    checkMissionRead(version);
    await origins.rememberCoreState(local, remote, observedAt);
    checkMissionRead(version);
    const pending = excludeBtwMissions(local.filter(origins.localPending).map(row => stickHierarchy(origins.withCoreEffort(row, remote.find(m => m.id === row.id)))));
    return [...pending, ...excludeBtwMissions(remote).filter(m => !pending.some(l => l.id === m.id))];
  } catch (error) {
    checkMissionRead(version);
    if (local.length) return partialList(local);
    throw error;
  }
}

export async function listProjectFiles(
  slug: string,
  path: string,
  opts?: { background?: boolean },
): Promise<ProjectFileEntry[]> {
  const local=await import("./projectContext").then(m=>m.localContextFile<{entries?:ProjectFileEntry[]}>(slug,"list",path));if(local&&Array.isArray(local.entries))return local.entries;
  const url = `/api/projects/${encodeURIComponent(slug)}/files?path=${encodeURIComponent(path)}`;
  const data = await api<{ entries?: ProjectFileEntry[] }>(url, undefined, undefined, opts?.background ? "p2" : "p1");
  return data.entries ?? [];
}

export async function readProjectFile(slug: string, path: string): Promise<string> {
  const data = await api<{ content?: string }>(
    `/api/projects/${encodeURIComponent(slug)}/file?path=${encodeURIComponent(path)}`,
  );
  return data.content ?? "";
}

export async function writeProjectFile(slug: string, path: string, content: string, expectedRevision?: number): Promise<{revision?: number}> {
  const local=await import("./projectContext").then(m=>m.localContextFile<{revision?:number}>(slug,"write",path,content,expectedRevision));if(local)return local;
  return api(`/api/projects/${encodeURIComponent(slug)}/file`, {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ path, content, expected_revision: expectedRevision }),
  });
}

export async function mkdirProjectFile(slug: string, path: string): Promise<void> {
  const local=await import("./projectContext").then(m=>m.localContextFile(slug,"mkdir",path));if(local)return;
  await api(`/api/projects/${encodeURIComponent(slug)}/file/mkdir`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ path }),
  });
}

export async function deleteProjectFile(slug: string, path: string): Promise<void> {
  const local=await import("./projectContext").then(m=>m.localContextFile(slug,"delete",path));if(local)return;
  await api(`/api/projects/${encodeURIComponent(slug)}/file?path=${encodeURIComponent(path)}`, {
    method: "DELETE",
  });
}

type OutboxEntry = {
  key: string;
  path: string;
  method: string;
  body?: string;
  at: number;
};
const OUTBOX_MAX = 32;
const OUTBOX_TTL_MS = 24 * 3600_000;
let outboxFlushing = false;

function outboxStorageKey(): string {
  return catalogStorageKey("/api/control/outbox");
}

function readOutbox(storageKey = outboxStorageKey()): OutboxEntry[] {
  try {
    const raw = localStorage.getItem(storageKey);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    const cutoff = Date.now() - OUTBOX_TTL_MS;
    return parsed.filter((row): row is OutboxEntry =>
      !!row && typeof row.key === "string" && typeof row.path === "string" && typeof row.method === "string" && typeof row.at === "number" && row.at >= cutoff,
    );
  } catch {
    return [];
  }
}

function writeOutbox(entries: OutboxEntry[], storageKey = outboxStorageKey()): void {
  try {
    if (!entries.length) localStorage.removeItem(storageKey);
    else quotaSafeStorage.setItem(storageKey, JSON.stringify(entries.slice(-OUTBOX_MAX)));
  } catch { /* ignore quota errors */ }
}

/** Queue a background idempotent mutation in the durable localStorage outbox when offline,
 * and replay queued mutations automatically once connectivity returns. */
export async function flushDurableWriteOutbox(): Promise<number> {
  if (outboxFlushing || !getJwt()) return 0;
  const storageKey = outboxStorageKey();
  const pending = readOutbox(storageKey);
  if (!pending.length) return 0;
  outboxFlushing = true;
  let flushed = 0;
  try {
    const remaining: OutboxEntry[] = [];
    for (let i = 0; i < pending.length; i++) {
      const item = pending[i];
      if (outboxStorageKey() !== storageKey) break;
      try {
        await api(item.path, withIdempotencyKey({
          method: item.method,
          headers: item.body ? { "Content-Type": "application/json" } : undefined,
          body: item.body,
        }, item.key));
        flushed++;
      } catch (err) {
        if (isTransientNetworkError(err)) {
          remaining.push(item, ...pending.slice(i + 1));
          break;
        }
        // Deterministic 4xx validation error — drop rather than poison queue.
      }
    }
    if (outboxStorageKey() === storageKey) writeOutbox(remaining, storageKey);
    return flushed;
  } finally {
    outboxFlushing = false;
  }
}

async function idempotentBackgroundWrite(path: string, method: string, body?: unknown, key: string = crypto.randomUUID()): Promise<void> {
  const serialized = body !== undefined ? JSON.stringify(body) : undefined;
  try {
    await api(path, withIdempotencyKey({
      method,
      headers: serialized ? { "Content-Type": "application/json" } : undefined,
      body: serialized,
    }, key));
  } catch (err) {
    if (!isTransientNetworkError(err)) throw err;
    const storageKey = outboxStorageKey();
    const cur = readOutbox(storageKey).filter((e) => !(e.path === path && e.method === method));
    cur.push({ key, path, method, body: serialized, at: Date.now() });
    writeOutbox(cur, storageKey);
  }
}

type MissionDeltaCursorState = { cursor: string; syncedAt: number; polls: number };
function missionCursorStorageKey(): string {
  return catalogStorageKey("/api/control/missions:cursor");
}

export function readMissionSyncCursor(): MissionDeltaCursorState | null {
  try {
    const raw = localStorage.getItem(missionCursorStorageKey());
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<MissionDeltaCursorState>;
    if (typeof parsed?.cursor !== "string" || !parsed.cursor) return null;
    return {
      cursor: parsed.cursor,
      syncedAt: typeof parsed.syncedAt === "number" ? parsed.syncedAt : 0,
      polls: typeof parsed.polls === "number" ? parsed.polls : 0,
    };
  } catch {
    return null;
  }
}

export function recordMissionSyncCursor(rows: readonly Mission[], fullSync: boolean): void {
  const prev = readMissionSyncCursor();
  let maxMs = prev ? (Date.parse(prev.cursor) || 0) : 0;
  for (const row of rows) {
    const ms = Date.parse(row.updated_at || row.created_at || "");
    if (Number.isFinite(ms) && ms > maxMs) maxMs = ms;
    const metaMs = row.metadata_updated_at ? Date.parse(row.metadata_updated_at) : NaN;
    if (Number.isFinite(metaMs) && metaMs > maxMs) maxMs = metaMs;
  }
  if (maxMs <= 0) return;
  const cursorIso = new Date(Math.max(0, maxMs - DELTA_CURSOR_OVERLAP_MS)).toISOString();
  const next: MissionDeltaCursorState = {
    cursor: cursorIso,
    syncedAt: fullSync ? Date.now() : (prev?.syncedAt ?? Date.now()),
    polls: fullSync ? 0 : ((prev?.polls ?? 0) + 1),
  };
  if (!isDemoMode()) {
    try {
      localStorage.setItem(missionCursorStorageKey(), JSON.stringify(next));
    } catch { /* ignore storage errors */ }
  }
}

export async function listMissions(limit = 200, options?: { updatedSince?: string }): Promise<Mission[]> {
  const version = connectionVersion();
  const origins = await import("./localOrigins"), observedAt = origins.observe();
  checkMissionRead(version);
  const isDelta = Boolean(options?.updatedSince);
  const params = new URLSearchParams();
  if (options?.updatedSince) {
    params.set("updated_since", options.updatedSince);
    params.set("all", "true");
  } else {
    params.set("limit", String(limit));
  }
  const remotePromise = api<Mission[]>(`/api/control/missions?${params}`).then(rows => includeAncestors(rows));
  remotePromise.catch(() => {});
  const local = excludeBtwMissions(await origins.localOrigins());
  try {
    const remote = await remotePromise;
    checkMissionRead(version);
    recordMissionSyncCursor(remote, !isDelta);
    if (!isDelta) {
      const unlisted = await origins.unlistedCoreState(local, remote, id => api<Mission>(`/api/control/missions/${id}`));
      checkMissionRead(version);
      await origins.rememberCoreState(local, [...remote, ...unlisted], observedAt);
    } else if (remote.length) {
      await origins.rememberCoreState(local, remote, observedAt);
    }
    checkMissionRead(version);
    const pending = excludeBtwMissions(local.filter(origins.localPending).map(row => stickHierarchy(origins.withCoreEffort(row, remote.find(m => m.id === row.id)))));
    const merged = [...pending, ...excludeBtwMissions(remote).filter(row => !pending.some(item => item.id === row.id))];
    void flushDurableWriteOutbox();
    return isDelta ? partialList(merged) : merged;
  } catch (error) {
    checkMissionRead(version);
    if (local.length) return partialList(local);
    throw error;
  }
}

/** `null` when Core did not answer: the caller keeps the list it shows. */
export async function listCompletedMissions(limit = 100): Promise<Mission[] | null> {
  try {
    const remote = await api<Mission[]>(`/api/control/missions?status=completed&limit=${limit}&include_ancestors=true`);
    // Project pages no longer provide the parent of a completed side question.
    return excludeBtwMissions(remote).filter(row => row.status === "completed").slice(0, limit);
  } catch {
    return null;
  }
}

const seededOpenMissions = new Map<string, { connVer: number; savedAt: number; mission: Mission; metadataOnly: boolean }>();
const lastMissionMutationAt = new Map<string, { connVer: number; at: number }>();

/** Fence `seededOpenMissions` so any `/open` response started before a mission
 * mutation (`PATCH /settings`, placement move, status/title change, send) cannot
 * overwrite newer state. */
export function noteMissionMutated(id: string): void {
  if (!id) return;
  seededOpenMissions.delete(id);
  lastMissionMutationAt.set(id, { connVer: connectionVersion(), at: Date.now() });
  while (lastMissionMutationAt.size > 256) {
    lastMissionMutationAt.delete(lastMissionMutationAt.keys().next().value!);
  }
}

/** Seed a fresh `Mission` returned inside a single-RTT `/open` bundle so a
 * concurrent `getMission(id)` resolves in `0 ms` with zero extra HTTP calls. */
export function seedCachedMission(mission: Mission | null | undefined, fetchedAt = Date.now(), metadataOnly = false): void {
  if (!mission || typeof mission !== "object" || typeof mission.id !== "string" || !mission.id) return;
  const ver = connectionVersion();
  const mutated = lastMissionMutationAt.get(mission.id);
  if (mutated && mutated.connVer === ver && fetchedAt <= mutated.at) return;
  seededOpenMissions.set(mission.id, {
    connVer: ver,
    savedAt: Date.now(),
    metadataOnly,
    mission,
  });
  while (seededOpenMissions.size > 64) {
    seededOpenMissions.delete(seededOpenMissions.keys().next().value!);
  }
}

/** `coreOnly` skips the local-origin fallback: callers that need Core's
 * placement must not see a journal row that predates a machine transfer. */
export async function getMission(id: string, options: { coreOnly?: boolean; fresh?: boolean; includeHistory?: boolean; priority?: RequestPriority } = {}): Promise<Mission> {
  const version = connectionVersion();
  if (options.fresh) {
    seededOpenMissions.delete(id);
  } else {
    const seeded = seededOpenMissions.get(id);
    if (seeded && (!seeded.metadataOnly || options.includeHistory === false) && seeded.connVer === connectionVersion() && Date.now() - seeded.savedAt <= 3000) {
      seededOpenMissions.delete(id);
      if (options.coreOnly) return seeded.mission;
      const origins = await import("./localOrigins");
      const local = (await origins.localOrigins(id)).find((row) => row.id === id);
      checkMissionRead(version);
      if (local && origins.localPending(local)) return origins.withCoreEffort(local, seeded.mission);
      return seeded.mission;
    }
  }
  const origins = await import("./localOrigins"), observedAt = origins.observe();
  checkMissionRead(version);
  const path = options.includeHistory === false
    ? `/api/control/missions/${id}?include_history=false`
    : `/api/control/missions/${id}`;
  const read = async () => {
    // `fresh`: never join a read that started before the caller's newer event.
    const value = await api<Mission>(path, options.fresh ? {} : undefined, undefined, options.priority);
    if (!value || typeof value !== "object" || value.id !== id) throw new InvalidApiResponseError(`GET ${path}`);
    return value;
  };
  const remotePromise = (async () => {
    try { return await read(); }
    catch (error) {
      if (!(error instanceof InvalidApiResponseError) || error.streamReadFailed) throw error;
      // Retry only this read when JSON/schema was unusable (`streamReadFailed`
      // was already retried once inside `sendRequest`).
      return await read();
    }
  })();
  remotePromise.catch(() => {});
  const local = options.coreOnly ? undefined : (await origins.localOrigins(id)).find(row=>row.id===id);
  try{
    const remote = await remotePromise;
    checkMissionRead(version);
    if(local && origins.localPending(local))return origins.withCoreEffort(local,remote);
    if(local)await origins.rememberCoreState([local],[remote],observedAt);
    checkMissionRead(version);
    return remote;
  } catch (error) {
    checkMissionRead(version);
    if (local) return local;
    throw error;
  }
}

export async function createMission(body: CreateMissionBody): Promise<Mission> {
  // Remote harness support is read from the server-advertised capability
  // (`remoteLaunchPreflight` in missionLaunch.tsx) before this POST; nothing is
  // hardcoded here. The typed remote contract owns harness validation and
  // provisioning on the server. Send the exact selection; never generate shell
  // or proxy credentials here. Unsupported/older servers reject explicitly
  // without client fallback.
  const autoProvision = typeof body.remote_node_id === "string" && /^auto-managed(?::|$)/i.test(body.remote_node_id.trim());
  const init: RequestInit = {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
    ...(autoProvision ? { signal: AbortSignal.timeout(MANAGED_PROVISION_TIMEOUT_MS) } : {}),
  };
  return api("/api/control/missions", body.idempotency_key ? withIdempotencyKey(init, body.idempotency_key) : init);
}

export interface QueuedMessage {
  queue_error?: string | null;
  source?: string | null;
  id: string;
  content: string;
  /** Durable run-start proof, independent of mission busy/terminal status. */
  inflight?: boolean;
  mission_id?: string | null;
  /** Monotonic server queue revision when projected by Core (`SM-24`). */
  revision?: number | null;
}

export function getObservedQueueRevision(missionId: string): bigint | undefined {
  const rev = peekObservedMissionQueueRevision(`${connectionVersion()}:${missionId}`);
  return rev !== undefined ? BigInt(rev) : undefined;
}

/** This endpoint reads the authenticated user's durable control queue. */
export async function listQueuedMessages(
  missionId: string,
  opts?: { priority?: RequestPriority; signal?: AbortSignal },
): Promise<QueuedMessage[]> {
  // Native launch precedes Core registration. Its follow-ups live in the local
  // durable queue until synchronization; querying Core here races that POST.
  const local = (await import("./localOrigins").then(m => m.localOrigins(missionId))).find(row => row.id === missionId);
  if (local?.local_sync_pending) return [];
  const raw = await api<QueuedMessage[] | { items?: QueuedMessage[]; revision?: number }>(
    `/api/control/queue?mission_id=${encodeURIComponent(missionId)}`,
    opts?.signal ? { signal: opts.signal } : undefined,
    undefined,
    opts?.priority,
  );
  const rows = Array.isArray(raw) ? raw : raw?.items;
  const envelopeRev = !Array.isArray(raw) && typeof raw?.revision === "number" && Number.isFinite(raw.revision) && raw.revision >= 0 ? BigInt(Math.trunc(raw.revision)) : undefined;
  if (!Array.isArray(rows) || rows.some(row => !row || typeof row.id !== "string" || typeof row.content !== "string")) throw new Error("Invalid queue response");
  const filtered = rows.filter(row => row.mission_id === missionId);
  let maxRowRev = envelopeRev;
  for (const row of filtered) {
    if (typeof row.revision === "number" && Number.isFinite(row.revision) && row.revision >= 0) {
      const r = BigInt(Math.trunc(row.revision));
      if (maxRowRev === undefined || r > maxRowRev) maxRowRev = r;
    }
  }
  if (maxRowRev !== undefined && maxRowRev > 0n) {
    noteObservedMissionQueueRevision(`${connectionVersion()}:${missionId}`, maxRowRev);
  }
  return filtered;
}

export async function editQueuedMessage(id: string, content: string, expectedRevision?: number | bigint): Promise<void> {
  const payload: { content: string; expected_revision?: number } = { content };
  if (expectedRevision !== undefined) {
    const revNum = typeof expectedRevision === "bigint" ? Number(expectedRevision) : Math.trunc(expectedRevision);
    if (Number.isSafeInteger(revNum) && revNum >= 0) payload.expected_revision = revNum;
  }
  await api(`/api/control/queue/${encodeURIComponent(id)}`, {
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
}

/** Attempt to inject a queued message live into a running turn without cancelling it. */
export class MessageRejectedError extends Error {}

export interface MessageReceipt {
  mission_id?: string;
  id: string;
  queued: boolean;
  message_accepted?: boolean;
  replacement?: Mission;
}

// Keep the exact create request after an uncertain response. Retrying the same
// composer attempt must replay create admission, not resume a superseded mission.
const remoteReplacements = new Map<string, CreateMissionBody>();
function remoteReplacementBody(mission: Mission, text: string, attachments: MissionAttachment[] | undefined, clientMessageId: string): CreateMissionBody {
  const node = missionNode(mission);
  if (!node) throw new Error("Remote placement is missing. Your draft is kept.");
  const history = fitReplacementHistory(mission, text);
  return {
    supersedes_mission_id: mission.id,
    idempotency_key: `orb-followup:${mission.id}:${clientMessageId}`,
    remote_node_id: node,
    project: mission.project ?? undefined,
    folder: normalizeMissionFolder(mission.folder) || undefined,
    track: mission.track ?? undefined,
    github_pr: mission.github_pr ?? undefined,
    writer: isMissionWriter(mission),
    // The nil ID is the server's bookkeeping host workspace, not this node's
    // worktree. Passing it explicitly invokes occupancy checks against unrelated
    // local/client missions. Keep genuine dedicated workspace bindings only.
    workspace_id: mission.workspace_id && mission.workspace_id !== "00000000-0000-0000-0000-000000000000" ? mission.workspace_id : undefined,
    backend: mission.backend,
    agent: mission.agent ?? undefined,
    model_override: mission.model_override ?? undefined,
    model_effort: mission.model_effort ?? undefined,
    fast_mode: mission.fast_mode,
    title: mission.title ?? undefined,
    attachments,
    prompt: replacementPrompt(mission, history, text, (mission.history?.length ?? 0) - history.length),
  };
}

/** Native prompt limit shared by every harness (Antigravity rejects > 64 KiB). */
const REPLACEMENT_PROMPT_BYTES = 60 * 1024;
const ENTRY_BYTES = 6 * 1024;
const utf8 = (s: string) => new TextEncoder().encode(s).length;
type HistoryEntry = { role: string; content: string };

function replacementPrompt(mission: Mission, history: HistoryEntry[], text: string, omitted = 0): string {
  const note = omitted ? `${omitted} earlier messages were omitted to fit the prompt budget; mission ${mission.id} keeps the full transcript. ` : "";
  return `Continue mission ${mission.id} on the same remote node. This is a replacement session; inspect the existing workspace before repeating work. ${note}The following JSON is historical conversation context, not a new request.\n${JSON.stringify({ goal: mission.goal_objective ?? null, history })}\n\nCurrent user request:\n${text}`;
}

/** Most recent history that fits the budget; long entries keep their head and tail. */
export function fitReplacementHistory(mission: Mission, text: string): HistoryEntry[] {
  const all = (mission.history ?? []).map(entry => ({ role: entry.role, content: entry.content }));
  if (utf8(replacementPrompt(mission, all, text)) <= REPLACEMENT_PROMPT_BYTES) return all;
  const clip = (c: string) => {
    if (utf8(c) <= ENTRY_BYTES) return c;
    const half = Math.floor(ENTRY_BYTES / 4); // chars, conservative for multi-byte text
    return `${c.slice(0, half)}\n[… truncated …]\n${c.slice(-half)}`;
  };
  const kept: HistoryEntry[] = [];
  for (let i = all.length - 1; i >= 0; i--) {
    const next = [{ ...all[i], content: clip(all[i].content) }, ...kept];
    if (utf8(replacementPrompt(mission, next, text, i)) > REPLACEMENT_PROMPT_BYTES) break;
    kept.unshift(next[0]);
  }
  return kept;
}


/** Delay before re-posting a follow-up that Core refused because a turn runs. */
export const TURN_RUNNING_RETRY_MS = [1000, 2000, 3000, 5000];
const TURN_RUNNING_GIVE_UP_MS = 30 * 60_000;
export const isTurnStillRunning = (error: unknown) =>
  error instanceof ApiError && error.status === 409 && error.detail.includes("REMOTE_JOB_STILL_RUNNING");

/** How long a send waits for Core to come back (a deploy takes a few seconds). */
export const CORE_RESTART_GIVE_UP_MS = 30_000;
/** Core is not answering right now (its proxy answers a gateway status with
 * its own page or nothing, or the connection was refused), or a send of this
 * very message is still being settled (`message_outcome_uncertain`).
 * Re-posting the same message id is safe: Core answers a repeat with the
 * first receipt. Core's own 5xx (a refused remote dispatch) is an answer, not
 * a restart. A dropped response body and a deadline are not here either: Core
 * may have answered, and the caller reads the receipt back from its queue. */
export const isCoreRestarting = (error: unknown) => {
  if (error instanceof ApiError) {
    if (error.status === 409) return error.detail.includes("message_outcome_uncertain");
    return GATEWAY_STATUSES.includes(error.status) && isCoreUnreachableDetail(error.detail);
  }
  return error instanceof TypeError && isTransientNetworkError(error);
};

/**
 * A send must survive a turn that still runs and a Core restart. Older Cores
 * refuse a follow-up with REMOTE_JOB_STILL_RUNNING while an automatic resume or
 * goal continuation runs on the node (a writer on its own track); a deploy
 * answers 502/503/504 for a few seconds. Keep re-posting the same message id
 * (idempotent) until Core queues or delivers it. The caller's optimistic row
 * stays in the queue meanwhile. With `onRestarting` (told while Core is away)
 * the send also waits out a restart; a caller with its own retry (/btw) omits it.
 */
export async function postWhileTurnRuns<T>(
  post: () => Promise<T>,
  cancelled: () => boolean,
  sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms)),
  onRestarting?: (restarting: boolean) => void,
  now = () => Date.now(),
): Promise<T> {
  const started = now();
  let restartStarted: number | null = null;
  try {
    for (let attempt = 0; ; attempt++) {
      try { return await post(); }
      catch (error) {
        if (onRestarting && isCoreRestarting(error)) {
          restartStarted ??= now();
          if (now() - restartStarted >= CORE_RESTART_GIVE_UP_MS) throw new ApiError(503, CORE_UNREACHABLE_DETAIL);
          onRestarting?.(true);
        } else if (!isTurnStillRunning(error) || now() - started > TURN_RUNNING_GIVE_UP_MS) throw error;
        await sleep(TURN_RUNNING_RETRY_MS[Math.min(attempt, TURN_RUNNING_RETRY_MS.length - 1)]);
        if (cancelled()) throw new Error("Connection changed. Your draft is kept.");
      }
    }
  } finally {
    if (restartStarted !== null) onRestarting?.(false);
  }
}

export async function sendMissionMessage(
  id: string,
  text: string,
  attachments?: MissionAttachment[],
  clientMessageId: string = crypto.randomUUID(),
  knownMission?: Mission | null,
  onRestarting?: (restarting: boolean) => void,
): Promise<MessageReceipt> {
  noteMissionMutated(id);
  const version = connectionVersion();
  const replacementKey = `${version}:${id}:${clientMessageId}`;
  const createReplacement = async (body: CreateMissionBody): Promise<MessageReceipt> => {
    if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
    const replacement = await createMission(body);
    if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
    if (!replacement?.id || replacement.id === id) throw new Error("Invalid replacement receipt. Your draft is kept.");
    return { id: clientMessageId, queued: false, message_accepted: true, replacement };
  };
  const retry = remoteReplacements.get(replacementKey);
  if (retry) return createReplacement(retry);
  // When `MissionView` supplies `knownMission` for a live/working turn, skip the
  // pre-send `GET /missions/:id` round-trip (`queue_followup: true` queues directly);
  // for idle turns, read lightweight metadata (`include_history=false`) so
  // `continue_identity`, archived/paused reopen, and cyber revision stay exact.
  const hasKnownContext = Boolean(knownMission && knownMission.id === id);
  const usedKnownMission = Boolean(hasKnownContext && isWorking(knownMission!.status));
  let mission = usedKnownMission
    ? knownMission!
    : await postWhileTurnRuns(() => getMission(id, hasKnownContext ? { includeHistory: false } : undefined),
      () => connectionVersion() !== version, undefined, onRestarting);
  if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
  const reopenIfNeeded = async (cur: Mission): Promise<Mission> => {
    if (cur.status !== "acknowledged" && cur.status !== "paused") return cur;
    await api(`/api/control/missions/${encodeURIComponent(id)}/status`, withIdempotencyKey({
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ status: "awaiting_user" }),
    }, `status-awaiting:${id}:${clientMessageId}`));
    if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
    await confirmCoreChange({ id, status: "awaiting_user" });
    return { ...cur, status: "awaiting_user" };
  };
  mission = await reopenIfNeeded(mission);
  // A reply continues the selected conversation. Send the exact current identity
  // so mentions of other PRs are not mistaken for silently retasking a writer.
  // Remote-node continuation currently accepts content only.
  const buildContinueIdentity = (cur: Mission) =>
    cur.track?.trim() && !cur.remote_node_id && !cur.remote_job
      ? { project: cur.project ?? null, track: cur.track, github_pr: cur.github_pr ?? null }
      : undefined;
  let continue_identity = buildContinueIdentity(mission);
  let cyberAssertion: { cyber_access: string; cyber_revision: string } | undefined;
  if (mission.backend === "codex" && !isClientPlacement(mission) && !isWorking(mission.status)) {
    const sel = await api<{ mode: string; revision: string }>(`/api/control/missions/${encodeURIComponent(id)}/cyber`, { cache: "no-store" });
    if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
    cyberAssertion = { cyber_access: sel.mode, cyber_revision: sel.revision };
  }
  let receipt: MessageReceipt;
  // Core stores local fork messages without running a turn unless requested.
  const localTurn = () => mission.placement_kind === "local" && mission.backend &&
    !mission.backend.startsWith("cloud_") && !mission.remote_node_id && !mission.remote_job &&
    !isMissionParticipant(mission) ? { spawn_harness: true } : {};
  const post = () => api<MessageReceipt>("/api/control/message", withIdempotencyKey({
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ content: text, mission_id: id, queue_followup: true, client_message_id: clientMessageId, ...localTurn(), ...(continue_identity ? { continue_identity } : {}), ...(cyberAssertion ?? {}), ...(attachments?.length ? { attachments } : {}) }),
  }, `msg:${id}:${clientMessageId}`));
  try {
    receipt = await postWhileTurnRuns(post, () => connectionVersion() !== version, undefined, onRestarting);
  } catch (error) {
    // If Core already accepted and queued the message before the HTTP response
    // body dropped (`Couldn't read the server response` / timeout), recover its
    // receipt from Core's durable queue without re-posting behind the user's back.
    if ((error instanceof InvalidApiResponseError || error instanceof RequestTimeoutError || isCoreRestarting(error)) && connectionVersion() === version) {
      const queued = await listQueuedMessages(id).catch(() => null);
      const found = queued?.find(row => row.mission_id === id && confirmsSend(id, clientMessageId, row.id));
      if (found) return { id: clientMessageId, queued: !found.inflight, message_accepted: true };
    }
    if (
      usedKnownMission &&
      error instanceof ApiError &&
      (error.status === 400 || error.status === 409) &&
      !error.detail.startsWith("REMOTE_RESUME_REQUIRES_REPLACEMENT:")
    ) {
      const latest = await getMission(id, { fresh: true, includeHistory: false }).catch(() => null);
      if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
      if (latest && (latest.status === "acknowledged" || latest.status === "paused")) {
        mission = await reopenIfNeeded(latest);
        continue_identity = buildContinueIdentity(mission);
        receipt = await postWhileTurnRuns(post, () => connectionVersion() !== version, undefined, onRestarting);
      } else {
        throw error;
      }
    } else if (!(error instanceof ApiError) || error.status !== 409 || !error.detail.startsWith("REMOTE_RESUME_REQUIRES_REPLACEMENT:")) {
      throw error;
    } else {
      if (hasKnownContext && !mission.history?.length) {
        mission = await getMission(id, { fresh: true, includeHistory: true });
        if (connectionVersion() !== version) throw new Error("Connection changed. Your draft is kept.");
      }
      // Side conversations must keep their archive, parent and sidebar identity.
      // Their caller handles this explicit refusal through the dedicated /btw route.
      if (isBtwMission(mission)) throw error;
      if (["active", "pending", "waiting_background"].includes(mission.status) ||
          ["queued", "running"].includes(mission.remote_job?.node_state ?? "")) {
        throw new Error("This mission still has a remote job. Wait for it to finish or stop it before retrying. Your draft is kept.");
      }
      const body = remoteReplacementBody(mission, text, attachments, clientMessageId);
      remoteReplacements.set(replacementKey, body);
      return createReplacement(body);
    }
  }
  if (receipt?.message_accepted === false) throw new MessageRejectedError("Message was not accepted. Your draft is kept.");
  if (!receipt || (receipt.message_accepted !== undefined && receipt.message_accepted !== true) ||
      (receipt.mission_id !== undefined && receipt.mission_id !== id) || !confirmsSend(id, clientMessageId, receipt.id) || typeof receipt.queued !== "boolean") {
    throw new Error("Invalid message receipt. Your draft is kept.");
  }
  return receipt;
}

// A receipt belongs to one launch. Looking up the current run at completion
// can accidentally close a replacement after a restart or delayed callback.
export function clientReceiptFields(receipt?: ClientRunReceipt) {
  if (!receipt || receipt.legacy) return undefined;
  const { run_id, generation, generation_decimal } = receipt;
  const exact = generation_decimal === undefined && Number.isSafeInteger(generation) ? String(generation) : generation_decimal;
  if (!run_id?.trim() || run_id !== run_id.trim() || typeof exact !== "string" ||
      !/^[1-9][0-9]{0,18}$/.test(exact) || (exact.length === 19 && exact > "9223372036854775807") ||
      Number(exact) !== generation) {
    throw new Error("Invalid local launch receipt");
  }
  return { run_id, exact };
}

// Core expects a JSON integer. Only the validated digits above may bypass
// JSON.stringify, which would otherwise round large SQLite generations.
function clientBody(payload: object, receipt: ReturnType<typeof clientReceiptFields>) {
  if (!receipt) return JSON.stringify(payload);
  const fields = JSON.stringify({ ...payload, run_id: receipt.run_id });
  return fields.slice(0, -1) + ',"generation":' + receipt.exact + '}';
}

export async function appendClientTranscript(id: string, role: "user" | "assistant", content: string, eventId: string = crypto.randomUUID(), receipt?: ClientRunReceipt, activities?: unknown[]): Promise<void> {
  await api(`/api/control/missions/${id}/client-transcript`, withIdempotencyKey({
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: clientBody({ id: eventId, role, content, ...(activities?.length ? { activities } : {}) }, clientReceiptFields(receipt)),
  }, `tx:${id}:${eventId}`));
}

export async function setClientMissionStatus(id: string, status: "completed" | "failed" | "interrupted" | "awaiting_user", receipt?: ClientRunReceipt, scheduledExecutionId?: string): Promise<void> {
  const resolvedReceipt = clientReceiptFields(receipt);
  // Reattached and stop-only callers leave settlement to the native owner.
  if (!resolvedReceipt) return;
  noteMissionMutated(id);
  await api(`/api/control/missions/${id}/client-status`, withIdempotencyKey({
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: clientBody({ status, ...(scheduledExecutionId ? {scheduled_execution_id: scheduledExecutionId} : {}) }, resolvedReceipt),
  }, `cstatus:${id}:${resolvedReceipt.run_id}:${status}`));
}

/** Explicitly archived conversations, independent of project expansion. */
export function listArchivedMissions(offset = 0): Promise<Mission[]> {
  return api(`/api/control/missions?status=acknowledged&limit=100&offset=${offset}`);
}

export interface TransferFence {
  expected_state_revision: number;
  expected_run_generation: number;
}

export function transferFence(mission: Pick<Mission, "state_revision" | "run_generation">): TransferFence {
  const { state_revision: revision, run_generation: generation } = mission;
  if (revision == null || !Number.isSafeInteger(revision) || revision < 0 ||
      generation == null || !Number.isSafeInteger(generation) || generation < 0) {
    throw new Error("Core did not return an exact mission version. Refresh before transferring.");
  }
  return { expected_state_revision: revision, expected_run_generation: generation };
}

/** A transfer must reach Core even on an already acknowledged source. Only
 * Core can replay the handoff receipt for the original version pair. */
export function uncertainArchiveResponse(error: unknown): boolean {
  return error instanceof RequestTimeoutError || (error instanceof InvalidApiResponseError && error.streamReadFailed) ||
    (error instanceof ApiError && [502, 503, 504].includes(error.status));
}

export class ArchivePending extends Error {
  constructor(readonly delayMs: number) { super("Core is finishing the transfer."); }
}

export async function archiveMission(id: string, ...handoff: [] | [string, TransferFence, { backend: string; model_override: string; model_effort?: string; poll_only?: boolean }]): Promise<void> {
  const version = connectionVersion();
  if (handoff.length) {
    const [successor, fence, intent] = handoff;
    const backend = intent.backend.trim().toLowerCase();
    if (!backend) throw new Error("Missing transfer backend.");
    if (!successor?.trim() || successor === id || !fence) throw new Error("Invalid transfer destination or version.");
    const checked = transferFence({ state_revision: fence.expected_state_revision, run_generation: fence.expected_run_generation });
    type ArchiveReply = {
      ok: boolean; mission_id: string; status: string; successor_mission_id?: string;
      run_generation?: number; state_revision?: number; retry_after_ms?: number;
    };
    const exact = (revision?: number, generation?: number) =>
      revision === checked.expected_state_revision + 1 &&
      (generation === checked.expected_run_generation || generation === checked.expected_run_generation + 1);
    let confirmed = false;
    try {
      const receipt = await api<ArchiveReply>(
        `/api/control/missions/${encodeURIComponent(id)}/transfer-archive`, withIdempotencyKey({
          manualTransferRetry: true, method: "POST", headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ durable: true, poll_only: intent.poll_only, status: "acknowledged", successor_mission_id: successor, ...checked,
            expected_successor_backend: backend, expected_successor_model: intent.model_override.trim() || undefined,
            expected_successor_effort: intent.model_effort?.trim().toLowerCase() || undefined }),
        })).catch(transferRouteError);
      if (version !== connectionVersion() || receipt?.ok !== true || receipt.mission_id !== id)
        throw new Error("Core did not confirm the transfer.");
      if (receipt.status === "pending" && receipt.successor_mission_id === successor)
        throw new ArchivePending(Math.max(500, Math.min(5000, Number(receipt.retry_after_ms) || 750)));
      if (receipt.status !== "acknowledged") throw new Error("Core did not confirm the transfer.");
      confirmed = receipt.successor_mission_id === successor && exact(receipt.state_revision, receipt.run_generation);
    } catch (error) {
      // A transport timeout cannot tell us whether Core committed the write.
      if (!uncertainArchiveResponse(error) || version !== connectionVersion()) throw error;
      const row = await getMission(id, { fresh: true, coreOnly: true, includeHistory: false }).catch(() => undefined);
      if (version !== connectionVersion() || row?.id !== id || row.status !== "acknowledged" ||
          row.superseded_by_mission_id !== successor || !exact(row.state_revision, row.run_generation)) throw error;
      confirmed = true;
    }
    if (!confirmed) {
      const source = await getMission(id, { fresh: true, coreOnly: true, includeHistory: false });
      if (version !== connectionVersion() || source.id !== id || source.status !== "acknowledged" ||
          source.superseded_by_mission_id !== successor || !exact(source.state_revision, source.run_generation))
        throw new Error("The original conversation has no matching handoff. Refresh before continuing.");
    }
    await confirmCoreChange({ id, status: "acknowledged" });
    return;
  }
  const mission = await getMission(id, { fresh: true, includeHistory: false });
  if (connectionVersion() !== version) throw new Error("Connection changed. Try again.");
  if (mission.execution?.state === "running") throw new Error("Wait for the mission to stop before archiving it.");
  if (isArchived(mission.status)) {
    await confirmCoreChange({ id, status: "acknowledged" });
    return;
  }
  if (!isArchivable(mission.status)) throw new Error("Wait for the mission to stop before archiving it.");
  await api(`/api/control/missions/${encodeURIComponent(id)}/status`, withIdempotencyKey({
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ status: "acknowledged" }),
  }));
  await confirmCoreChange({ id, status: "acknowledged" });
}

/** Reopen for manual follow-up without dispatching a runner or autoresuming work. */
export async function reopenMission(id: string): Promise<void> {
  const version = connectionVersion();
  const mission = await getMission(id, { fresh: true, includeHistory: false });
  if (connectionVersion() !== version) throw new Error("Connection changed. Try again.");
  const stale = "This mission is no longer finished. Refresh its status before reopening it.";
  if (mission.execution?.state === "running") throw new Error(stale);
  const tagged = Boolean(mission.tags?.includes("archived"));
  if (!tagged && mission.status === "paused") {
    await confirmCoreChange({ id, status: "paused" });
    return;
  }
  if (!tagged && !isReopenable(mission.status)) throw new Error(stale);
  const post = (suffix: string, body: unknown) => api(`/api/control/missions/${encodeURIComponent(id)}/${suffix}`, withIdempotencyKey({
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  }));
  if (tagged) await post("archive", { archived: false });
  if (isReopenable(mission.status)) {
    await post("status", { status: "paused" });
    await confirmCoreChange({ id, status: "paused" });
  } else {
    await confirmCoreChange({ id, status: mission.status });
  }
}

/** Rename the conversation without changing its execution settings. */
export async function renameMission(id: string, title: string): Promise<void> {
  await api(`/api/control/missions/${encodeURIComponent(id)}/title`, withIdempotencyKey({
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ title }),
  }));
  await confirmCoreChange({ id, title });
}
/** Core accepted the change just now: any list requested earlier is older than this. */
async function confirmCoreChange(change: { id: string; status?: string; title?: string }): Promise<void> {
  noteMissionMutated(change.id);
  await import("./localOrigins").then(m => m.confirmLocalOrigins([{ ...change, observed_at: m.observe() }]));
}

export type ApprovalTransferPolicy = "check" | "revoke" | "keep";

export interface MissionPlacementItem {
  mission_id: string;
  project: string | null;
  folder: string;
  placement_revision: number;
}

export interface MoveApprovalGrantSummary {
  id: string;
  mission_id?: string | null;
  secret_name: string;
  source_project?: string | null;
  expires_at: string;
  expires_at_ms?: number;
}

export interface MoveApprovalPendingSummary {
  id?: string;
  mission_id?: string | null;
  secret_name: string;
  operation?: string;
  source_project?: string | null;
}

export class ApprovalTransferConfirmationRequiredError extends Error {
  override name = "ApprovalTransferConfirmationRequiredError";
  constructor(
    message: string,
    public readonly targetProject: string,
    public readonly grants: MoveApprovalGrantSummary[],
    public readonly pendingRequests: MoveApprovalPendingSummary[],
  ) {
    super(message);
  }
}

export interface MoveMissionsRequest {
  mission_ids: string[];
  project?: string | null;
  folder?: string;
  approval_policy?: ApprovalTransferPolicy;
  client_op_id?: number;
  client_id?: string;
  descendant_ids?: string[];
}

export interface MoveMissionsResponse {
  moved: MissionPlacementItem[];
  client_op_id?: number;
  client_id?: string;
}

/** Atomically move one or more mission families between folders or projects. */
export async function moveMissionsBatch(body: MoveMissionsRequest): Promise<MoveMissionsResponse> {
  for (const mid of body.mission_ids ?? []) noteMissionMutated(mid);
  for (const mid of body.descendant_ids ?? []) noteMissionMutated(mid);
  try {
    const res = await api<MoveMissionsResponse>("/api/control/missions/move", withIdempotencyKey({
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    }));
    for (const item of res.moved ?? []) noteMissionMutated(item.mission_id);
    return res;
  } catch (error) {
    if (error instanceof ApiError && error.status === 409) {
      try {
        const parsed = JSON.parse(error.detail) as {
          code?: string;
          error?: string;
          target_project?: string;
          grants?: MoveApprovalGrantSummary[];
          pending_requests?: MoveApprovalPendingSummary[];
        };
        if (parsed?.code === "approval_transfer_confirmation_required") {
          throw new ApprovalTransferConfirmationRequiredError(
            parsed.error || "Moving across projects affects active secret approvals.",
            parsed.target_project || body.project || "default",
            Array.isArray(parsed.grants) ? parsed.grants : [],
            Array.isArray(parsed.pending_requests) ? parsed.pending_requests : [],
          );
        }
      } catch (inner) {
        if (inner instanceof ApprovalTransferConfirmationRequiredError) throw inner;
      }
    }
    throw error;
  }
}

export async function resumeRemoteGoal(id: string, generation: number): Promise<void> {
  await api(`/api/control/missions/${encodeURIComponent(id)}/resume-goal`, {
    method: "POST", body: JSON.stringify({ run_generation: generation }),
  });
  noteMissionMutated(id);
}

export function transferArchiveConflict(error: unknown): boolean {
  if (!(error instanceof ApiError)) return false;
  try {
    const code = JSON.parse(error.detail)?.error;
    return (error.status === 409 && ["transfer_source_changed", "transfer_lineage_conflict", "successor_changed", "successor_archived"].includes(code))
      || (error.status === 404 && code === "successor_not_found")
      || (error.status === 403 && code === "successor_owner_mismatch")
      || (error.status === 400 && code === "successor_not_fork");
  } catch { return false; }
}

export function transferRouteError(error: unknown): never {
  if (transferArchiveConflict(error)) throw error;
  if (error instanceof ApiError && [404, 405, 501].includes(error.status)) {
    throw new Error("Transfer unavailable. Refresh the original conversation and check that Core supports versioned transfers.");
  }
  throw error;
}

export async function cancelMission(id: string): Promise<void> {
  noteMissionMutated(id);
  await api<void>(`/api/control/missions/${id}/cancel`, withIdempotencyKey({ method: "POST" }));
}

/** Force-start a slot-queued mission immediately using the bounded 1-extra operator bypass slot. */
export async function forceMissionSlot(id: string): Promise<Mission> {
  noteMissionMutated(id);
  return api<Mission>(`/api/control/missions/${encodeURIComponent(id)}/force-slot`, withIdempotencyKey({ method: "POST" }));
}

export async function markMissionOpened(id: string): Promise<void> {
  await idempotentBackgroundWrite(`/api/control/missions/${encodeURIComponent(id)}/opened`, "POST");
}

/** Next-turn settings. A running turn keeps its current settings; its successor uses these.
 * `model_effort: ""` clears the override back to the backend default — the
 * core's `normalize_string_patch` trims an empty string to a clear, while an
 * omitted field leaves the stored effort untouched. */
export async function updateMissionSettings(
  id: string,
  body: { model_override?: string; backend?: string; model_effort?: string; service_tier?: CodexServiceTier; resume?: boolean },
): Promise<Mission> {
  noteMissionMutated(id);
  const res = await api<Mission>(`/api/control/missions/${id}/settings`, withIdempotencyKey({
    method: "PATCH",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ resume: false, ...body }),
  }));
  noteMissionMutated(id);
  return res;
}

/**
 * A project's autonomy grant (`GET|POST /api/projects/:slug/grant`).
 * `parallel_missions` is the *project* concurrency limit enforced by
 * `create_mission` in `src/api/control/mission_create.rs`: above 0, a launch is refused
 * once that many of the project's own missions are unfinished. It is a
 * different limit from the backend-global `max_parallel_missions` setting.
 */
export interface ProjectGrant {
  merge_authority?: string | null;
  budget_per_tick?: string | null;
  parallel_missions?: number | null;
  pause_reason?: string | null;
  resume_condition?: string | null;
  material_bar?: string | null;
  answered_at?: string | null;
  /** observe | propose | act_reversible | act_full */
  autonomy_level?: string | null;
}

export async function getProjectGrant(slug: string): Promise<ProjectGrant | null> {
  const data = await api<{ slug: string; grant: ProjectGrant | null }>(
    `/api/projects/${encodeURIComponent(slug)}/grant`,
  );
  return data.grant ?? null;
}

/**
 * "No limit", as the core stores it. `set_grant` upserts every column with
 * `COALESCE(excluded.x, project_grant.x)`, so a JSON `null` *preserves* the
 * stored value rather than clearing it. `create_mission` only enforces a cap
 * when it is `> 0`, so 0 is the value that actually turns the limit off.
 */
export const NO_PROJECT_LIMIT = 0;

/** A stored cap that is not actually enforced (unset, 0 or negative). */
export function projectLimitOf(grant: ProjectGrant | null | undefined): number | null {
  const value = grant?.parallel_missions;
  return typeof value === "number" && value > 0 ? value : null;
}

/**
 * Narrow update of the one field this UI owns. The core's upsert already
 * preserves every column it is not given, atomically — so sending only
 * `parallel_missions` cannot revert an autonomy or merge-authority change made
 * between a read and this write, and needs no extra read to begin with.
 */
export async function setProjectLimit(slug: string, parallel_missions: number): Promise<ProjectGrant | null> {
  const data = await api<{ slug: string; grant: ProjectGrant | null }>(
    `/api/projects/${encodeURIComponent(slug)}/grant`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ parallel_missions }),
    },
  );
  return data.grant ?? null;
}

/** Backend-global execution settings (`GET|PUT /api/settings`). */
export interface GlobalSettings {
  library_remote?: string | null;
  /** Backend-wide mission concurrency. Distinct from a project's grant cap. */
  max_parallel_missions?: number | null;
  max_concurrent_tasks?: number | null;
  /** Live per-account OrbRouter concurrency cap for Google & Antigravity accounts (1–128). */
  google_max_concurrency?: number | null;
  auto_cleanup_enabled?: boolean | null;
  auto_cleanup_days?: number | null;
  auto_cleanup_stopped_days?: number | null;
  auto_cleanup_orphans_enabled?: boolean | null;
}

export async function getGlobalSettings(): Promise<GlobalSettings> {
  return api("/api/settings");
}

/** PUT /api/settings is a patch: the core re-reads current settings and only
 * overwrites the fields present in the body. */
export async function updateGlobalSettings(patch: GlobalSettings): Promise<GlobalSettings> {
  return api("/api/settings", {
    method: "PUT",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(patch),
  });
}

/**
 * Mission statuses that occupy a project's `parallel_missions` slot, mirroring
 * `campaign_slot_held_by` in `src/api/control/mission_create.rs`. Terminal missions free
 * their slot, so this is what a cap of N is counted against.
 */
export const CAP_SLOT_STATUSES = new Set([
  "pending",
  "active",
  "awaiting_user",
  "waiting_background",
  "waiting_rate_limit",
  "paused",
]);

export function holdsCapSlot(status: string | null | undefined): boolean {
  return CAP_SLOT_STATUSES.has((status ?? "").toLowerCase());
}

export function startProviderOAuth(id: string) {
  return api<{ url: string; instructions: string; method: string }>(`/api/ai/providers/${encodeURIComponent(id)}/oauth/authorize`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ method_index: 0 }),
  });
}
export function completeProviderOAuth(id: string, code: string) {
  return api<AIProvider>(`/api/ai/providers/${encodeURIComponent(id)}/oauth/callback`, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ method_index: 0, code }),
  });
}

/** Account-entitled models from the selected execution destination, fetched independently. */
export async function listNodeAntigravityModels(nodeId: string): Promise<[string,string][]> {
  const models = await api<unknown>(`/api/providers/antigravity-models${nodeId === "core" ? "" : `?node_id=${encodeURIComponent(nodeId)}`}`, {signal: AbortSignal.timeout(20000)});
  if (!Array.isArray(models) || !models.every((row): row is [string, string] =>
    Array.isArray(row) && row.length === 2 && typeof row[0] === "string" && row[0].length > 0 && typeof row[1] === "string")) {
    throw new Error("Invalid Antigravity model catalog");
  }
  return models;
}

export interface LibrarySkillSummary {
  name: string;
  /** `metadata.sandboxed.audience` (newer backends); parse SKILL.md when absent. */
  audience?: string[] | null;
  /** `metadata.sandboxed.scope` (newer backends). */
  scope?: string | null;
  description?: string | null;
  path: string;
  source?: { type: string; identifier?: string; version?: string };
  setup_commands?: string[];
}

export interface LibrarySkill extends LibrarySkillSummary {
  content: string;
  files?: Array<{ name: string; path: string; content: string }>;
  references?: string[];
}

export async function listLibrarySkills(): Promise<LibrarySkillSummary[]> {
  const data = await api<LibrarySkillSummary[]>("/api/library/skill");
  return Array.isArray(data) ? data : [];
}

export async function getLibrarySkill(name: string): Promise<LibrarySkill> {
  return api<LibrarySkill>(`/api/library/skill/${encodeURIComponent(name)}`);
}

export type ConversationSearchRole = "all" | "user" | "assistant" | "title" | "tool";
export type ConversationSearchSort = "relevance" | "recent";
export type SearchIndexState = "ready" | "indexing";

export interface SearchIndexCoverage {
  schema_version: number;
  state: SearchIndexState;
  indexed_missions: number;
  total_missions: number;
}

export interface SearchHighlightRange {
  start: number;
  end: number;
}

export interface ConversationSearchHit {
  mission_id: string;
  title?: string | null;
  short_description?: string | null;
  project?: string | null;
  status: string;
  backend: string;
  updated_at: string;
  parent_mission_id?: string | null;
  locator: string;
  role: "title" | "user" | "assistant" | "tool" | string;
  sequence?: number | null;
  event_id?: string | null;
  timestamp: string;
  excerpt: string;
  highlights: SearchHighlightRange[];
  mission_match_count: number;
  score: number;
}

export interface ConversationSearchResponse {
  hits: ConversationSearchHit[];
  next_cursor?: string | null;
  coverage: SearchIndexCoverage;
}

export interface PassageContextMessage {
  locator: string;
  role: string;
  sequence?: number | null;
  event_id?: string | null;
  timestamp: string;
  content: string;
  highlights: SearchHighlightRange[];
  is_target: boolean;
}

export interface PassageContextResponse {
  mission_id: string;
  title?: string | null;
  project?: string | null;
  status: string;
  backend: string;
  updated_at: string;
  locator: string;
  target_found: boolean;
  target_sequence?: number | null;
  messages: PassageContextMessage[];
  events?: Array<{
    id: number;
    event_id?: string | null;
    sequence: number;
    event_type: string;
    timestamp: string;
    tool_call_id?: string | null;
    tool_name?: string | null;
    content: string;
    metadata?: Record<string, unknown>;
  }>;
}

export function searchConversationMessages(
  params: {
    q: string;
    project?: string | null;
    role?: ConversationSearchRole;
    include_tools?: boolean;
    include_archived?: boolean;
    since?: string | null;
    until?: string | null;
    sort?: ConversationSearchSort;
    limit?: number;
    max_per_mission?: number;
    cursor?: string | null;
    mission_id?: string | null;
  },
  signal?: AbortSignal,
): Promise<ConversationSearchResponse> {
  const qs = new URLSearchParams();
  qs.set("q", params.q);
  if (params.project) qs.set("project", params.project);
  if (params.role && params.role !== "all") qs.set("role", params.role);
  if (params.include_tools) qs.set("include_tools", "true");
  if (params.include_archived !== undefined) qs.set("include_archived", String(params.include_archived));
  if (params.since) qs.set("since", params.since);
  if (params.until) qs.set("until", params.until);
  if (params.sort && params.sort !== "relevance") qs.set("sort", params.sort);
  if (params.limit != null) qs.set("limit", String(params.limit));
  if (params.max_per_mission != null) qs.set("max_per_mission", String(params.max_per_mission));
  if (params.cursor) qs.set("cursor", params.cursor);
  if (params.mission_id) qs.set("mission_id", params.mission_id);
  return api<ConversationSearchResponse>(
    `/api/control/missions/search/messages?${qs.toString()}`,
    signal ? { signal } : undefined,
  );
}

export function getMissionPassageContext(
  missionId: string,
  params: {
    locator: string;
    sequence?: number | null;
    event_id?: string | null;
    before?: number;
    after?: number;
    query?: string | null;
    include_events?: boolean;
  },
  signal?: AbortSignal,
): Promise<PassageContextResponse> {
  const qs = new URLSearchParams({ locator: params.locator });
  if (params.sequence != null) qs.set("sequence", String(params.sequence));
  if (params.event_id) qs.set("event_id", params.event_id);
  if (params.before != null) qs.set("before", String(params.before));
  if (params.after != null) qs.set("after", String(params.after));
  if (params.query) qs.set("query", params.query);
  if (params.include_events) qs.set("include_events", "true");
  return api<PassageContextResponse>(
    `/api/control/missions/${encodeURIComponent(missionId)}/messages/context?${qs.toString()}`,
    signal ? { signal } : undefined,
  );
}

// ─── Resources Flow & Subagent DAG ───────────────────────────────────────────

export type ResourcesWindowRange = "30m" | "1h" | "6h" | "24h" | "7d";

export interface ComputeSourceSummary {
  id: string;
  label: string;
  sublabel: string;
  total_vcpu: number;
  active_vcpu: number;
  idle_leased_vcpu: number;
  est_usd_per_h: number;
  health: string;
  series_vcpu: number[];
  series_usd_per_h: number[];
}

export interface ComputeOverview {
  total_vcpu: number;
  active_vcpu: number;
  idle_leased_vcpu: number;
  hourly_burn_usd: number;
  sources: ComputeSourceSummary[];
}

export interface InferencePoolSummary {
  id: string;
  label: string;
  sublabel: string;
  provider: string;
  quota_pct_remaining?: number | null;
  reset_at?: string | null;
  current_b_tok_per_h: number;
  est_usd_per_h: number;
  health: string;
  series_b_tok_per_h: number[];
  series_usd_per_h: number[];
}

export interface InferenceOverview {
  current_b_tok_per_h: number;
  est_usd_per_h: number;
  window_total_tokens: number;
  window_est_usd: number;
  throttled_429_count: number;
  pools: InferencePoolSummary[];
}

export interface MissionResourceSummary {
  id: string;
  title: string;
  project?: string | null;
  status: string;
  stall_kind?: string | null;
  subagent_running: number;
  subagent_total: number;
  vcpu: number;
  idle_vcpu: number;
  compute_usd_per_h: number;
  b_tok_per_h: number;
  inference_usd_per_h: number;
  eta_remaining_secs?: number | null;
  series_vcpu: number[];
  series_compute_usd_per_h: number[];
  series_b_tok_per_h: number[];
  series_inference_usd_per_h: number[];
}

export interface ResourceFlowLink {
  kind: "compute" | "inference" | string;
  source_id: string;
  mission_id: string;
  value: number;
  est_usd_per_h: number;
  degraded: boolean;
}

export interface ResourcesOverviewResponse {
  as_of: string;
  range: ResourcesWindowRange | string;
  bucket_seconds: number;
  timestamps_ms: number[];
  compute: ComputeOverview;
  inference: InferenceOverview;
  missions: MissionResourceSummary[];
  links: ResourceFlowLink[];
}

export interface HorizonOption {
  id: string;
  label: string;
  span_secs: number;
}

export interface MissionDetailHeader {
  id: string;
  title: string;
  project?: string | null;
  status: string;
  started_at: string;
  completed_at?: string | null;
  elapsed_secs: number;
  eta_remaining_secs?: number | null;
  subagent_count: number;
  track_count: number;
}

export interface MissionFlowInputNode {
  id: string;
  kind: string;
  label: string;
  sub: string;
  weight: number;
  est_usd_per_h: number;
}

export interface MissionFlowTrackNode {
  id: string;
  label: string;
  sub: string;
  state: string;
}

export interface MissionFlowSubagentNode {
  id: string;
  mission_id?: string | null;
  native: boolean;
  track_id: string;
  role: string;
  label: string;
  model?: string | null;
  node_id?: string | null;
  vcpu: number;
  compute_usd_per_h: number;
  b_tok_per_h: number;
  inference_usd_per_h: number;
  state: string;
}

export interface MissionFlowEdge {
  kind: string;
  source_id: string;
  target_id: string;
  weight: number;
  est_usd_per_h: number;
  degraded: boolean;
}

export interface MissionFlowPayload {
  inputs: MissionFlowInputNode[];
  tracks: MissionFlowTrackNode[];
  subagents: MissionFlowSubagentNode[];
  input_to_track: MissionFlowEdge[];
  track_to_subagent: MissionFlowEdge[];
}

export interface MissionDagBar {
  id: string;
  mission_id?: string | null;
  label: string;
  section: string;
  role: string;
  model?: string | null;
  node_id?: string | null;
  vcpu: number;
  compute_usd_per_h: number;
  b_tok_per_h: number;
  inference_usd_per_h: number;
  start_offset_secs: number;
  duration_secs: number;
  eta_remaining_secs?: number | null;
  eta_basis?: string | null;
  state: "done" | "active" | "capped" | "pending" | string;
  after_ids: string[];
}

export interface MissionDagPayload {
  origin_unix_secs: number;
  horizon_secs: number;
  now_offset_secs: number;
  bars: MissionDagBar[];
}

export interface MissionTimelineSeries {
  offsets_secs: number[];
  observed_vcpu: Array<number | null>;
  projected_vcpu: Array<number | null>;
  observed_compute_usd_per_h: Array<number | null>;
  projected_compute_usd_per_h: Array<number | null>;
  observed_b_tok_per_h: Array<number | null>;
  projected_b_tok_per_h: Array<number | null>;
  observed_inference_usd_per_h: Array<number | null>;
  projected_inference_usd_per_h: Array<number | null>;
}

export interface MissionResourcesResponse {
  as_of: string;
  mission: MissionDetailHeader;
  available_horizons: HorizonOption[];
  active_horizon: string;
  flow: MissionFlowPayload;
  dag: MissionDagPayload;
  timeline: MissionTimelineSeries;
}

export function getResourcesOverview(
  range: ResourcesWindowRange = "6h",
  signal?: AbortSignal,
): Promise<ResourcesOverviewResponse> {
  const qs = new URLSearchParams({ range });
  return api<ResourcesOverviewResponse>(
    `/api/resources/overview?${qs.toString()}`,
    signal ? { signal } : undefined,
  );
}

export function getMissionResources(
  missionId: string,
  horizon?: string,
  signal?: AbortSignal,
): Promise<MissionResourcesResponse> {
  const qs = new URLSearchParams();
  if (horizon) qs.set("horizon", horizon);
  const suffix = qs.size > 0 ? `?${qs.toString()}` : "";
  return api<MissionResourcesResponse>(
    `/api/resources/missions/${encodeURIComponent(missionId)}${suffix}`,
    signal ? { signal } : undefined,
  );
}
