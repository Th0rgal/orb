import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  antigravityBaseModel,
  canonicalAntigravityModelId,
  DEFAULT_EFFORT,
  DEFAULT_EFFORT_LABEL,
  defaultEffort,
  defaultEffortLabel,
  EFFORT_BY_HARNESS,
  EFFORT_LADDER,
  effortDisplayParts,
  effortLabel,
  harnessSupportsEffort,
  normalizeEffort,
  supportedEfforts,
} from "../src/effort";
import effortDefaults from "../../shared/orb-spec/fixtures/effort-defaults.json";

// vitest runs with `orb/` as the cwd; the core lives one level up.
const SETTINGS_LEAN = resolve(__dirname, "../../lean/OrbCore/OrbCore/MissionSettings.lean");
const CONTROL_LEAN = resolve(__dirname, "../../lean/OrbBin/OrbBin/ClaudeControl.lean");

describe("an unset effort runs at the shared default", () => {
  it("mirrors Core's single definition", () => {
    const source = readFileSync(CONTROL_LEAN, "utf8");
    expect(source.match(/^def defaultModelEffort : String := "(\w+)"$/m)?.[1]).toBe(DEFAULT_EFFORT);
    expect(effortDefaults.default_effort).toBe(DEFAULT_EFFORT);
    // The harnesses Core resolves an empty effort on are the ones offered the default here.
    const resolved = source.slice(source.indexOf("def resolveModelEffort"), source.indexOf("def buildWarmClaudeArgs"));
    const coreBackends = [...resolved.matchAll(/backend == "(\w+)"/g)].map((m) => m[1]);
    expect(coreBackends.sort()).toEqual(["claudecode", "codex", "pi"]);
    for (const backend of coreBackends) expect(defaultEffort(backend)).toBe(DEFAULT_EFFORT);
  });

  it("replays shared/orb-spec/fixtures/effort-defaults.json", () => {
    for (const c of effortDefaults.cases) {
      expect(defaultEffort(c.backend, c.model), `${c.backend} ${c.model}`).toBe(c.effort);
      expect(defaultEffortLabel(c.backend, c.model), `${c.backend} ${c.model}`).toBe(c.label);
      expect(effortLabel("", c.backend, c.model)).toBe(c.label);
    }
  });

  it("keeps an explicit effort as chosen", () => {
    expect(effortLabel("high", "codex", "gpt-6-astra")).toBe("High");
    expect(effortLabel("high", "antigravity", "gemini-4-neon")).toBe("High");
    expect(effortLabel("xhigh", "claudecode")).toBe("XHigh");
  });

  it("resolves Antigravity chain model ids the way Core's proxy does", () => {
    expect(canonicalAntigravityModelId("gemini-4-neon")).toBe("gemini-4-neon-medium");
    expect(canonicalAntigravityModelId(" antigravity/gemini-4-neon-eap ")).toBe("gemini-4-neon-medium");
    expect(canonicalAntigravityModelId("agy-model")).toBe("gemini-4-carbon-medium");
    expect(canonicalAntigravityModelId("agy-demo")).toBe("gemini-4-argon-medium");
    expect(canonicalAntigravityModelId("gemini-4-neon-high")).toBe("gemini-4-neon-high");
    expect(canonicalAntigravityModelId("agy-model-high")).toBe("gemini-4-carbon-high");
    expect(canonicalAntigravityModelId("agy-demo-low")).toBe("gemini-4-argon-low");
    expect(canonicalAntigravityModelId("antigravity/claude-opus-5-5")).toBe("antigravity/claude-opus-5-5");
  });
});

/**
 * Re-derive the accepted ladder from the core's own gate,
 * `normalizeModelEffortForBackend`, so Orb's table cannot drift from the
 * server that validates it.
 */
function effortsFromCore(): Record<string, string[]> {
  const source = readFileSync(SETTINGS_LEAN, "utf8");
  const fn = source.slice(source.indexOf("def normalizeModelEffortForBackend"));
  const body = fn.slice(0, fn.indexOf("| _ => none"));
  const out: Record<string, string[]> = {};
  for (const [, backends, arms] of body.matchAll(/((?:\|\s*some\s+"\w+"\s*)+)=>\s*\n\s*([^\n]+)/g)) {
    const ladder = [...arms.matchAll(/level == "(\w+)"/g)].map((m) => m[1]);
    for (const [, backend] of backends.matchAll(/some\s+"(\w+)"/g)) {
      out[backend] = ladder;
    }
  }
  return out;
}

describe("effort options come from the core's own gate", () => {
  it("matches normalize_model_effort_for_backend exactly", () => {
    const core = effortsFromCore();
    expect(Object.keys(core).sort()).toEqual(["antigravity", "claudecode", "codex", "pi"]);
    for (const [backend, ladder] of Object.entries(core)) {
      expect(supportedEfforts(backend)).toEqual(ladder);
    }
    expect(Object.keys(EFFORT_BY_HARNESS).sort()).toEqual(Object.keys(core).sort());
  });

  it("never offers 'ultra', which the Codex/OpenAI Responses gate rejects", () => {
    // normalize_model_effort_for_backend and /v1/responses cap Codex at 'max',
    // so offering 'ultra' would produce a 400 on create.
    expect(EFFORT_LADDER).not.toContain("ultra");
    expect(normalizeEffort("ultra", "codex")).toBeNull();
  });

  it("offers nothing for harnesses the core forces to null", () => {
    for (const backend of ["opencode", "grok", "gemini", "", null, undefined]) {
      expect(supportedEfforts(backend)).toEqual([]);
      expect(harnessSupportsEffort(backend)).toBe(false);
      expect(normalizeEffort("high", backend)).toBeNull();
    }
  });
});

describe("normalizeEffort keeps an invalid selection out of a payload", () => {
  it("keeps a supported level and drops everything else", () => {
    expect(normalizeEffort("high", "codex")).toBe("high");
    expect(normalizeEffort("MAX", "claudecode")).toBe("max");
    expect(normalizeEffort("  xhigh  ", "codex")).toBe("xhigh");
    expect(normalizeEffort("turbo", "codex")).toBeNull();
    expect(normalizeEffort("", "codex")).toBeNull();
    expect(normalizeEffort(null, "codex")).toBeNull();
  });

  it("drops a level when the harness changes to one that cannot take it", () => {
    // Codex → OpenCode: the stored effort must not ride along.
    expect(normalizeEffort("max", "opencode")).toBeNull();
  });

  it("labels an unset effort as the backend default, never a guessed level", () => {
    expect(effortLabel(null)).toBe(DEFAULT_EFFORT_LABEL);
    expect(effortLabel("")).toBe(DEFAULT_EFFORT_LABEL);
    expect(effortLabel("nonsense")).toBe(DEFAULT_EFFORT_LABEL);
    expect(effortLabel("xhigh")).toBe("XHigh");
  });
});

it("Antigravity offers only native efforts and makes the required default explicit",()=>{
 expect(supportedEfforts("antigravity")).toEqual(["low","medium","high"]);
 expect(normalizeEffort("xhigh","antigravity")).toBeNull();
 expect(effortLabel(null,"antigravity","gemini-4-argon")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","agy-demo")).toBe("Default (Medium)");
 expect(effortLabel("low","antigravity","gemini-4-argon")).toBe("Low");
 expect(effortLabel(null,"antigravity","agy-model")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","gemini-4-carbon")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","gemini-4-carbon-medium")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","agy-model-medium")).toBe("Default (Medium)");
 expect(antigravityBaseModel("gemini-4-carbon-high")).toBe("gemini-4-carbon");
 expect(antigravityBaseModel("agy-model-high")).toBe("gemini-4-carbon");
 expect(antigravityBaseModel("gemini-4-carbon-eap")).toBe("gemini-4-carbon");
 expect(antigravityBaseModel("gemini-4-argon-low")).toBe("gemini-4-argon");
 expect(antigravityBaseModel("agy-demo-low")).toBe("gemini-4-argon");
 expect(effortLabel(null,"antigravity","gemini-4-neon")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","gemini-4-neon-eap")).toBe("Default (Medium)");
 expect(effortLabel(null,"antigravity","gemini-4-neon-medium")).toBe("Default (Medium)");
 expect(effortLabel("low","antigravity","gemini-4-neon")).toBe("Low");
 expect(antigravityBaseModel("gemini-4-neon")).toBe("gemini-4-neon");
 expect(antigravityBaseModel("gemini-4-neon-eap")).toBe("gemini-4-neon");
 expect(antigravityBaseModel("gemini-4-neon-high")).toBe("gemini-4-neon");
 expect(antigravityBaseModel("gemini-4-neon-low")).toBe("gemini-4-neon");
 expect(effortDisplayParts(null, "antigravity", "gemini-4-carbon")).toEqual({ prefix: "Default (", text: "Medium", suffix: ")" });
 expect(effortDisplayParts("high", "antigravity", "gemini-4-carbon")).toEqual({ text: "High" });
 expect(effortDisplayParts(null, "custom", "foo")).toEqual({ text: "Default" });
});
