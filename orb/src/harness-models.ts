import type { HarnessChoice } from "./api";
import { harnessRank } from "./harnesses";
import { GOOGLE_PLAN_NOTICE } from "./googleAiPlan";

/** Native account models belong to an execution destination. On Core, remote
 * nodes, and this computer when Antigravity runs on Core's accounts, Core's
 * Antigravity catalog keeps the harness selectable while per-machine discovery
 * resolves; this computer's local login uses only its own sign-in. */
export function destinationHarnessChoices(
  core: HarnessChoice[],
  machine: string,
  accountModels: [string, string][] | undefined,
  localVibeInstalled = false,
  localClaudeModels: [string, string][] = [],
  localOpenCodeModels: [string, string][] = [],
  antigravityUsesCore = machine !== "local",
  googlePlanModels: Partial<Record<"opencode" | "pi", [string, string][]>> = {},
): HarnessChoice[] {
  const coreAntigravity = core.find(choice => choice.backend.id === "antigravity");
  const choices = core.filter(choice => choice.backend.id !== "antigravity" && choice.backend.id !== "gemini");
  // This computer's Claude Code lists what its own sign-in can run, always keeping Opus first as default.
  if (machine === "local" && localClaudeModels.length) {
    const ordered = [...localClaudeModels].sort(([a], [b]) => {
      const aOpus = a.startsWith("claude-opus") ? 0 : 1;
      const bOpus = b.startsWith("claude-opus") ? 0 : 1;
      return aOpus - bOpus;
    });
    const models = ordered.map(([value, label]) => ({ value, label: `This computer — ${label}` }));
    const index = choices.findIndex(choice => choice.backend.id === "claudecode");
    if (index >= 0) choices[index] = { ...choices[index], models };
    else choices.unshift({ backend: { id: "claudecode", name: "Claude Code" }, models });
  }
  // This computer's OpenCode lists models from its own ~/.config/opencode/opencode.json + CLI.
  if (machine === "local" && localOpenCodeModels.length) {
    const models = localOpenCodeModels.map(([value, label]) => ({ value, label }));
    const index = choices.findIndex(choice => choice.backend.id === "opencode");
    if (index >= 0) choices[index] = { ...choices[index], models };
    else {
      choices.push({ backend: { id: "opencode", name: "OpenCode", native_plan: true }, models });
      choices.sort((a, b) => harnessRank(a.backend.id) - harnessRank(b.backend.id));
    }
  }
  if (machine === "local" && localVibeInstalled && !choices.some(choice => choice.backend.id === "vibe")) {
    choices.push({
      backend: { id: "vibe", name: "Mistral Vibe" },
      models: [{ value: "mistral/mistral-vibe-cli-latest", label: "Mistral Vibe", description: "Uses this computer's native Vibe account" }],
    });
  }
  const antigravityModels = accountModels !== undefined
    ? accountModels.map(([value, label]) => ({ value, label }))
    : antigravityUsesCore && coreAntigravity?.models.length
      ? coreAntigravity.models
      : [];
  if (antigravityModels.length) {
    choices.push({
      backend: { id: "antigravity", name: "Antigravity CLI", native_plan: true },
      models: antigravityModels,
    });
    choices.sort((a, b) => harnessRank(a.backend.id) - harnessRank(b.backend.id));
  }
  // The Google AI Ultra plan runs only through this computer's own OpenCode/Pi sign-in.
  if (machine === "local") {
    for (const [id, name] of [["opencode", "OpenCode"], ["pi", "Pi"]] as const) {
      const plan = googlePlanModels[id] ?? [];
      if (!plan.length) continue;
      const extra = plan.map(([value, label]) => ({ value, label, description: GOOGLE_PLAN_NOTICE }));
      const index = choices.findIndex(choice => choice.backend.id === id);
      if (index >= 0) {
        const known = new Set(choices[index].models.map(m => m.value));
        choices[index] = { ...choices[index], models: [...choices[index].models, ...extra.filter(m => !known.has(m.value))] };
      } else {
        choices.push({ backend: { id, name, ...(id === "opencode" ? { native_plan: true } : {}) }, models: extra });
        choices.sort((a, b) => harnessRank(a.backend.id) - harnessRank(b.backend.id));
      }
    }
  }
  return choices;
}
