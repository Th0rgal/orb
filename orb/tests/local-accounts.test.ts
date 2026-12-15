import { beforeEach, expect, it, vi } from "vitest";

// Core's catalog for the harnesses, and what this computer's CLIs report for themselves.
const core = [
  { backend: { id: "claudecode", name: "Claude Code" }, models: [{ value: "claude-fable-5-2", label: "Fable" }] },
  { backend: { id: "opencode", name: "OpenCode" }, models: [{ value: "builtin/smart", label: "Smart" }] },
  { backend: { id: "antigravity", name: "Antigravity CLI" }, models: [{ value: "gemini-4-neon", label: "Gemini 4 Neon" }] },
];
vi.mock("../src/api", async original => ({ ...await original<typeof import("../src/api")>(), listHarnessChoices: vi.fn(async () => core) }));
vi.mock("../src/localAgents", async original => ({
  ...await original<typeof import("../src/localAgents")>(),
  localInstalled: () => [
    { id: "claudecode", installed: true, path: "/bin/claude", models: [["claude-opus-local", "Opus"]] },
    { id: "opencode", installed: true, path: "/bin/opencode", models: [["orbrouter/builtin/smart", "Local smart"]] },
    { id: "antigravity", installed: true, path: "/bin/agy", models: [["agy-carbon", "Carbon"]] },
  ],
}));
beforeEach(() => { vi.resetModules(); localStorage.clear(); });

const models = (choices: { backend: { id: string }; models: { value: string }[] }[], id: string) =>
  choices.find(c => c.backend.id === id)?.models.map(m => m.value);

it("defaults to this computer's login and its own models", async () => {
  const accounts = await import("../src/localAccounts");
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(accounts.localAccountSource("claudecode")).toBe("local");
  expect(models(pick.harnessChoices("local"), "claudecode")).toEqual(["claude-opus-local"]);
  expect(models(pick.harnessChoices("local"), "opencode")).toEqual(["orbrouter/builtin/smart"]);
});

it("with Core accounts, a local harness lists Core's catalog instead of probing its CLI", async () => {
  const accounts = await import("../src/localAccounts");
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  accounts.setLocalAccountSource("claudecode", "core");
  accounts.setLocalAccountSource("opencode", "core");
  expect(JSON.parse(localStorage.getItem("orb.localAccountSource")!)).toEqual({ claudecode: "core", opencode: "core" });
  expect(models(pick.harnessChoices("local"), "claudecode")).toEqual(["claude-fable-5-2"]);
  expect(models(pick.harnessChoices("local"), "opencode")).toEqual(["builtin/smart"]);
  // A stored local OpenCode id maps back to Core's id rather than to the local namespace.
  pick.setHarnessPick({ backend: "opencode", model: "orbrouter/builtin/smart" });
  expect(pick.effectivePick("local")?.model).toBe("builtin/smart");
  // Other destinations are unaffected by the per-computer choice.
  expect(models(pick.harnessChoices("core"), "claudecode")).toEqual(["claude-fable-5-2"]);
});

it("Antigravity can run on Core accounts and keeps Core's catalog while live models resolve", async () => {
  const accounts = await import("../src/localAccounts");
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(accounts.supportsCoreAccounts("antigravity")).toBe(true);
  expect(models(pick.harnessChoices("local"), "antigravity")).toEqual(["agy-carbon"]);
  accounts.setLocalAccountSource("antigravity", "core");
  expect(accounts.localAccountSource("antigravity")).toBe("core");
  // Before /api/providers/antigravity-models resolves for the current connection, Core's catalog keeps Antigravity selectable.
  expect(models(pick.harnessChoices("local"), "antigravity")).toEqual(["gemini-4-neon"]);
  pick.setNodeAntigravityModels({ [`${(await import("../src/api")).connectionVersion()}:core`]: [["gemini-4-carbon", "Carbon"]] });
  expect(models(pick.harnessChoices("local"), "antigravity")).toEqual(["gemini-4-carbon"]);
});

it("refreshDestinationCatalog refreshes Core Antigravity models for local when using Core accounts or a bound Core-account override", async () => {
  const api = await import("../src/api");
  const accounts = await import("../src/localAccounts");
  const pick = await import("../src/harnessPick");
  const spy = vi.spyOn(api, "listNodeAntigravityModels").mockResolvedValue([["gemini-4-neon", "Gemini 4 Neon"]]);
  pick.refreshDestinationCatalog("local");
  expect(spy).not.toHaveBeenCalled();
  // An existing local mission bound to Core accounts refreshes Core's catalog even if new drafts default to Local login.
  pick.refreshDestinationCatalog("local", "core");
  await new Promise(resolve => setTimeout(resolve, 0));
  expect(spy).toHaveBeenCalledTimes(1);
  expect(spy).toHaveBeenCalledWith("core");
  accounts.setLocalAccountSource("antigravity", "core");
  pick.refreshDestinationCatalog("local");
  await new Promise(resolve => setTimeout(resolve, 0));
  expect(spy).toHaveBeenCalledTimes(2);
});

it("on macOS Antigravity keeps the local sign-in and says why", async () => {
  const platform = vi.spyOn(navigator, "platform", "get").mockReturnValue("MacIntel");
  try {
    const accounts = await import("../src/localAccounts");
    accounts.setLocalAccountSource("antigravity", "core");
    expect(accounts.supportsCoreAccounts("antigravity")).toBe(false);
    expect(accounts.localAccountSource("antigravity")).toBe("local");
    expect(accounts.ANTIGRAVITY_LINUX_ONLY).toMatch(/Linux/);
    expect(accounts.supportsCoreAccounts("codex")).toBe(true);
  } finally { platform.mockRestore(); }
});
