import { createSignal, type Accessor } from "solid-js";

export type DemoPreset = "showcase" | "stress";
export type DemoTab = "chat" | "providers" | "inbox" | "projects";

export interface DemoConfig {
  enabled: boolean;
  preset: DemoPreset;
  theme?: "dark" | "light";
  tab?: DemoTab;
  btw: boolean;
  freeze: boolean;
}

export const DEMO_API_URL = "https://demo.orb.local";
export const DEMO_JWT = "orb-demo-jwt.v1.deterministic";

const DEFAULT_CONFIG: DemoConfig = {
  enabled: false,
  preset: "showcase",
  theme: undefined,
  tab: undefined,
  btw: false,
  freeze: false,
};

let initialized = false;
let currentConfig: DemoConfig = { ...DEFAULT_CONFIG };
let resetTransportHook: ((preset: DemoPreset) => void) | null = null;

const [demoPresetAccessor, setDemoPresetSignal] = createSignal<DemoPreset>("showcase");
const [demoEnabledAccessor, setDemoEnabledSignal] = createSignal<boolean>(false);

function parseBoolParam(raw: string | null): boolean {
  if (!raw) return false;
  const v = raw.trim().toLowerCase();
  return v === "1" || v === "true" || v === "yes" || v === "on";
}

function parsePreset(raw: string | null): DemoPreset | undefined {
  if (!raw) return undefined;
  const v = raw.trim().toLowerCase();
  if (v === "showcase" || v === "stress") return v;
  return undefined;
}

function parseTheme(raw: string | null): "dark" | "light" | undefined {
  if (!raw) return undefined;
  const v = raw.trim().toLowerCase();
  if (v === "dark" || v === "light") return v;
  return undefined;
}

function parseTab(raw: string | null): DemoTab | undefined {
  if (!raw) return undefined;
  const v = raw.trim().toLowerCase();
  if (v === "chat" || v === "providers" || v === "inbox" || v === "projects") return v;
  return undefined;
}

export function parseDemoSearch(search: string): DemoConfig {
  const params = new URLSearchParams(search.startsWith("?") ? search.slice(1) : search);
  const demoParam = params.get("demo");
  const demoAsPreset = parsePreset(demoParam);
  const enabled = Boolean(demoAsPreset) || parseBoolParam(demoParam);
  const preset = parsePreset(params.get("preset")) ?? demoAsPreset ?? "showcase";
  const theme = parseTheme(params.get("theme"));
  const tab = parseTab(params.get("tab"));
  const btw = parseBoolParam(params.get("btw"));
  const freeze = parseBoolParam(params.get("freeze"));
  return { enabled, preset, theme, tab, btw, freeze };
}

function ensureInitialized(): void {
  if (initialized) return;
  const search = typeof window !== "undefined" && window.location ? window.location.search : "";
  initDemoMode(search);
}

export function isDemoMode(): boolean {
  ensureInitialized();
  return currentConfig.enabled;
}

export function getDemoConfig(): DemoConfig {
  ensureInitialized();
  return { ...currentConfig };
}

export const demoPreset: Accessor<DemoPreset> = demoPresetAccessor;
export const demoEnabled: Accessor<boolean> = demoEnabledAccessor;

export function registerDemoResetHook(hook: ((preset: DemoPreset) => void) | null): void {
  resetTransportHook = hook;
}

export function initDemoMode(search?: string): DemoConfig {
  const query =
    search !== undefined
      ? search
      : typeof window !== "undefined" && window.location
        ? window.location.search
        : "";
  currentConfig = parseDemoSearch(query);
  initialized = true;
  setDemoEnabledSignal(currentConfig.enabled);
  setDemoPresetSignal(currentConfig.preset);
  if (currentConfig.enabled && currentConfig.theme && typeof document !== "undefined") {
    document.documentElement.dataset.theme = currentConfig.theme;
  }
  if (currentConfig.enabled) {
    resetTransportHook?.(currentConfig.preset);
  }
  return { ...currentConfig };
}

export function setDemoPreset(preset: DemoPreset): void {
  ensureInitialized();
  if (preset !== "showcase" && preset !== "stress") return;
  currentConfig = { ...currentConfig, enabled: true, preset };
  setDemoEnabledSignal(true);
  setDemoPresetSignal(preset);
  resetTransportHook?.(preset);
  if (typeof window !== "undefined" && window.history && window.location) {
    try {
      const url = new URL(window.location.href);
      if (!url.searchParams.has("demo")) url.searchParams.set("demo", "1");
      url.searchParams.set("preset", preset);
      window.history.replaceState(window.history.state, "", url.toString());
    } catch {
      /* ignore history restrictions in synthetic test environments */
    }
  }
}

export function resetDemoState(options?: { disable?: boolean }): void {
  if (options?.disable) {
    initialized = false;
    currentConfig = { ...DEFAULT_CONFIG };
    setDemoEnabledSignal(false);
    setDemoPresetSignal("showcase");
    resetTransportHook?.("showcase");
    return;
  }
  resetTransportHook?.(currentConfig.preset);
}
