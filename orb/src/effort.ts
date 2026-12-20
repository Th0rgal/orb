/** Reasoning effort accepted by Core and each native harness. */
export const EFFORT_LADDER = ["low", "medium", "high", "xhigh", "max"] as const;
export type Effort = (typeof EFFORT_LADDER)[number];

export const EFFORT_BY_HARNESS: Readonly<Record<string, readonly Effort[]>> = {
  antigravity: ["low", "medium", "high"],
  codex: EFFORT_LADDER,
  claudecode: EFFORT_LADDER,
  pi: ["low", "medium", "high", "xhigh"],
};

/** The efforts this harness accepts. Empty when it ignores effort entirely. */
export function supportedEfforts(backend?: string | null): readonly Effort[] {
  return (backend && EFFORT_BY_HARNESS[backend]) || [];
}

export function harnessSupportsEffort(backend?: string | null): boolean {
  return supportedEfforts(backend).length > 0;
}

/**
 * The effort actually usable on `backend`, or null for "let the backend pick"
 * (which is sent by omitting `model_effort` on create, and by an explicit empty
 * string on the settings patch — the core trims that to a clear).
 * An effort the harness no longer accepts normalizes away instead of riding
 * along into a request the server would reject.
 */
export function normalizeEffort(effort: string | null | undefined, backend?: string | null): Effort | null {
  const value = (effort ?? "").trim().toLowerCase();
  if (!value) return null;
  const allowed = supportedEfforts(backend);
  return allowed.includes(value as Effort) ? (value as Effort) : null;
}

const LABELS: Record<Effort, string> = {
  low: "Low",
  medium: "Medium",
  high: "High",
  xhigh: "XHigh",
  max: "Max",
};

/**
 * The effort a mission runs at when none is chosen. Mirrors Core's
 * `defaultModelEffort` (lean/OrbBin/OrbBin/ClaudeControl.lean), the one
 * definition every dispatch path reads.
 */
export const DEFAULT_EFFORT: Effort = "medium";

/** Menu/chip text for an unset effort on a harness that picks its own level. */
export const DEFAULT_EFFORT_LABEL = "Default";

export function effortLabel(effort: string | null | undefined, backend?: string | null, model?: string | null): string {
  const value = (effort ?? "").trim().toLowerCase() as Effort;
  return LABELS[value] ?? defaultEffortLabel(backend, model);
}

/**
 * Split an effort label into its compact core (`Medium`) and optional verbose
 * wrapper (`Default (` / `)`) so narrow dock bars can hide `"Default ()"` via CSS
 * while preserving the full accessible label.
 */
export function effortDisplayParts(
  effort: string | null | undefined,
  backend?: string | null,
  model?: string | null,
): { prefix?: string; text: string; suffix?: string } {
  const value = (effort ?? "").trim().toLowerCase() as Effort;
  if (LABELS[value]) return { text: LABELS[value] };
  const level = defaultEffort(backend, model);
  return level
    ? { prefix: `${DEFAULT_EFFORT_LABEL} (`, text: LABELS[level], suffix: ")" }
    : { text: DEFAULT_EFFORT_LABEL };
}

/**
 * The level an unset effort runs at, or null when the harness decides.
 * Antigravity bakes effort into Carbon/Argon/Neon model ids: an id that names
 * a level keeps it, a bare one (or its `-eap` / legacy `agy-*` alias) takes
 * the default, and any other Antigravity model is left to the CLI.
 */
export function defaultEffort(backend?: string | null, model?: string | null): Effort | null {
  if (backend !== "antigravity") return supportedEfforts(backend).includes(DEFAULT_EFFORT) ? DEFAULT_EFFORT : null;
  const id = model ?? "";
  const tier = id.match(/^(?:gemini-4-carbon|agy-model|gemini-4-argon|agy-demo|gemini-4-neon)(?:-(low|medium|high))?$/);
  if (tier) return (tier[1] as Effort | undefined) ?? DEFAULT_EFFORT;
  return /^gemini-4-(?:carbon|argon|neon)-eap$/.test(id) ? DEFAULT_EFFORT : null;
}

export function defaultEffortLabel(backend?: string | null, model?: string | null): string {
  const level = defaultEffort(backend, model);
  return level ? `${DEFAULT_EFFORT_LABEL} (${LABELS[level]})` : DEFAULT_EFFORT_LABEL;
}

/**
 * CLIProxyAPI's effort-baked id for an Antigravity model, as Core resolves it
 * (`canonicalAntigravityProxyModelId`): a bare Carbon/Argon/Neon id takes the default.
 */
export function canonicalAntigravityModelId(raw: string): string {
  const m0 = raw.trim();
  const m = m0.startsWith("antigravity/") ? m0.slice(12) : m0;
  const level = defaultEffort("antigravity", m);
  return level ? `${antigravityBaseModel(m)}-${level}` : m0;
}

/** Compatibility for missions saved with legacy `agy-*` or CLI effort-specific Carbon/Argon/Neon IDs. */
export function antigravityBaseModel(model?: string | null): string | undefined {
  if (!model) return undefined;
  if (/^(?:gemini-4-carbon|agy-model)(?:-(?:low|medium|high)|-eap)?$/.test(model)) return "gemini-4-carbon";
  if (/^(?:gemini-4-argon|agy-demo)(?:-(?:low|medium|high)|-eap)?$/.test(model)) return "gemini-4-argon";
  if (/^gemini-4-neon(?:-(?:low|medium|high)|-eap)?$/.test(model)) return "gemini-4-neon";
  return model;
}
