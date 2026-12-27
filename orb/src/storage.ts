/**
 * localStorage that never throws. Reads are parsed once and kept in memory
 * keyed by the stored text, so a hot path does not re-parse JSON; writes go
 * to memory first and then through to storage. When storage refuses a write
 * (quota, private mode) the value still lives in memory for this session.
 *
 * Values returned by `readJson` may be shared with later readers: copy before
 * mutating unless the result is written back with `writeJson`.
 */
import { createSignal, getListener, onCleanup, type Accessor } from "solid-js";
import { log } from "./log";
import { isDemoMode } from "./demo/demoMode";

type Entry = { raw: string | null; value: unknown; unsaved?: boolean };
const memory = new Map<string, Entry>();
const keySignals = new Map<string, [Accessor<number>, (fn: (n: number) => number) => void]>();
const jsonSignalSyncers = new Map<string, Set<() => void>>();

function trackKey(key: string): void {
  if (!getListener()) return;
  let sig = keySignals.get(key);
  if (!sig) {
    sig = createSignal(0);
    keySignals.set(key, sig);
  }
  sig[0]();
}

function bumpKey(key: string): void {
  keySignals.get(key)?.[1]((n) => n + 1);
  const syncs = jsonSignalSyncers.get(key);
  if (syncs) for (const fn of syncs) fn();
}

/** Invalidate cached entry for `key` and wake fine-grained readers after an external storage sync. */
export function notifyExternalStorageChange(key: string): void {
  memory.delete(key);
  bumpKey(key);
}

const demoMemoryStorage = new Map<string, string>();
const demoStorageShim: Storage = {
  get length() { return demoMemoryStorage.size; },
  clear() { demoMemoryStorage.clear(); },
  getItem(key: string) { return demoMemoryStorage.has(key) ? demoMemoryStorage.get(key)! : null; },
  key(index: number) { return Array.from(demoMemoryStorage.keys())[index] ?? null; },
  removeItem(key: string) { demoMemoryStorage.delete(key); },
  setItem(key: string, value: string) { demoMemoryStorage.set(key, String(value)); },
};

function storage(): Storage | undefined {
  if (isDemoMode()) return demoStorageShim;
  try { return typeof localStorage === "undefined" ? undefined : localStorage; } catch { return undefined; }
}

function isRebuildableCacheKey(k: string): boolean {
  return (
    k.startsWith("orb.software.inventory.v1:") ||
    k.startsWith("orb.catalog:") ||
    (k.startsWith("orb.btw:v1:") && k.includes("\"orb:inbox-digest:"))
  );
}

/** Evict rebuildable offline caches (`orb.catalog:*`, `orb.software.inventory.v1:*`,
 * and AI inbox digest summaries) when WebKit `localStorage` hits its 5 MB quota so
 * durable transfer receipts, session tokens, outbox items, and user prefs succeed. */
function evictRebuildableStorageCaches(store: Storage, keepKey: string): boolean {
  let evicted = false;
  try {
    for (let i = store.length - 1; i >= 0; i--) {
      const k = store.key(i);
      if (k && k !== keepKey && isRebuildableCacheKey(k)) {
        store.removeItem(k);
        memory.delete(k);
        evicted = true;
      }
    }
  } catch { /* ignore iteration errors */ }
  return evicted;
}

function setItemWithQuotaRecovery(store: Storage, key: string, raw: string): void {
  try {
    store.setItem(key, raw);
  } catch (error) {
    if (evictRebuildableStorageCaches(store, key)) {
      store.setItem(key, raw);
      return;
    }
    throw error;
  }
}

/** Direct `localStorage.setItem` replacement that evicts rebuildable caches and retries
 * once on `QuotaExceededError`, while still throwing if durable storage remains unavailable. */
export const quotaSafeStorage = {
  setItem(key: string, value: string): void {
    const store = storage();
    if (!store) throw new Error("localStorage is unavailable");
    setItemWithQuotaRecovery(store, key, value);
    memory.delete(key);
  },
};

/** The stored text, or `null`. Never throws. */
export function readString(key: string): string | null {
  trackKey(key);
  const held = memory.get(key);
  if (held?.unsaved) return typeof held.value === "string" ? held.value : held.raw;
  try { return storage()?.getItem(key) ?? null; } catch { return held?.raw ?? null; }
}

/** Store text. Returns false when storage refused it (the value is kept in memory). */
export function writeString(key: string, value: string): boolean {
  try {
    const store = storage();
    if (!store) throw new Error("localStorage is unavailable");
    setItemWithQuotaRecovery(store, key, value);
    memory.delete(key);
    return true;
  } catch (error) {
    memory.set(key, { raw: value, value, unsaved: true });
    log.warn("storage.write", error instanceof Error ? error.message : String(error), { key });
    return false;
  }
}

export function removeKey(key: string): void {
  memory.delete(key);
  try { storage()?.removeItem(key); } catch { /* nothing stored to forget */ }
}

/**
 * Parsed JSON at `key`, or `fallback` when it is missing, malformed or
 * rejected by `valid`.
 */
export function readJson<T>(key: string, fallback: T, valid?: (value: unknown) => boolean): T {
  trackKey(key);
  const held = memory.get(key);
  if (held?.unsaved) return held.value as T;
  let raw: string | null;
  try { raw = storage()?.getItem(key) ?? null; } catch { raw = held?.raw ?? null; }
  if (raw === null) return fallback;
  if (held && held.raw === raw) return (held.value === undefined ? fallback : held.value) as T;
  let value: unknown;
  try { value = JSON.parse(raw); } catch { value = undefined; }
  if (value === null || (valid && !valid(value))) value = undefined;
  memory.set(key, { raw, value });
  return (value === undefined ? fallback : value) as T;
}

/** Store `value` as JSON. Never throws; returns false when storage refused it. */
export function writeJson(key: string, value: unknown): boolean {
  let raw: string;
  try { raw = JSON.stringify(value); } catch (error) { log.warn("storage.serialize", String(error), { key }); return false; }
  try {
    const store = storage();
    if (!store) throw new Error("localStorage is unavailable");
    setItemWithQuotaRecovery(store, key, raw);
    memory.set(key, { raw, value });
    return true;
  } catch (error) {
    memory.set(key, { raw, value, unsaved: true });
    log.warn("storage.write", error instanceof Error ? error.message : String(error), { key });
    return false;
  }
}

/** A signal persisted as JSON at `key`. */
export function jsonSignal<T>(key: string, fallback: T, valid?: (value: unknown) => boolean): [Accessor<T>, (next: T) => void] {
  const [value, setValue] = createSignal<T>(readJson(key, fallback, valid));
  const sync = () => setValue(() => readJson(key, fallback, valid));
  let set = jsonSignalSyncers.get(key);
  if (!set) {
    set = new Set();
    jsonSignalSyncers.set(key, set);
  }
  set.add(sync);
  if (getListener()) onCleanup(() => set?.delete(sync));
  return [value, (next: T) => { setValue(() => next); writeJson(key, next); }];
}

/** Test hook: drop the in-memory copies. */
export function resetStorageCache(): void { memory.clear(); }

/** A plain JSON object (not an array). */
export const isRecord = (value: unknown): boolean => !!value && typeof value === "object" && !Array.isArray(value);
