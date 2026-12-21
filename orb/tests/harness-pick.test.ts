import { beforeEach, expect, it, vi } from "vitest";

const choices = [
  { backend: { id: "codex", name: "Codex" }, models: [{ value: "gpt", label: "GPT" }] },
  { backend: { id: "claudecode", name: "Claude Code" }, models: [{ value: "fable", label: "Fable" }, { value: "opus", label: "Opus" }] },
];
vi.mock("../src/api", async original => ({ ...await original<typeof import("../src/api")>(), listHarnessChoices: vi.fn(async () => choices) }));
beforeEach(() => { vi.resetModules(); localStorage.clear(); });

it("removes a withdrawn native catalog on its destination while preserving other machines", async () => {
  const api = await import("../src/api");
  const pick = await import("../src/harnessPick");
  const discover = vi.spyOn(api, "listNodeAntigravityModels");
  try {
    discover.mockResolvedValueOnce([["carbon", "Carbon"]]);
    await pick.refreshNodeAntigravityModels("core");
    discover.mockResolvedValueOnce([["neon", "Neon"]]);
    await pick.refreshNodeAntigravityModels("babylon");
    expect(pick.harnessChoices("babylon")[0].models[0].value).toBe("neon");
    discover.mockResolvedValueOnce([]);
    await pick.refreshNodeAntigravityModels("babylon");
    expect(pick.harnessChoices("babylon")).toEqual([]);
    expect(pick.harnessChoices("core")[0].models[0].value).toBe("carbon");
  } finally {
    discover.mockRestore();
  }
});

it("has no pick until the catalog is known", async () => {
  const { effectivePick } = await import("../src/harnessPick");
  expect(effectivePick()).toBeNull();
});

it("falls back to Claude Code's first model, then keeps an explicit pick", async () => {
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "fable" });
  pick.setHarnessPick({ backend: "codex", model: "gpt", effort: "high" });
  expect(JSON.parse(localStorage.getItem("orb.harnessPick")!)).toMatchObject({ backend: "codex" });
  expect(pick.effectivePick()?.backend).toBe("codex");
});

it("drops a stored effort the harness never accepted", async () => {
  localStorage.setItem("orb.harnessPick", JSON.stringify({ backend: "claudecode", model: "opus", effort: "not-a-level" }));
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "opus", effort: undefined });
});

it("ignores an unreadable stored pick", async () => {
  localStorage.setItem("orb.harnessPick", "{broken");
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "fable" });
});

it("migrates retired claude-fable-5-1 stored picks to the available Fable successor while keeping explicit Fable 5.2 / Mythos 5.2 picks", async () => {
  const apiMod = await import("../src/api");
  vi.mocked(apiMod.listHarnessChoices).mockResolvedValueOnce([
    {
      backend: { id: "claudecode", name: "Claude Code" },
      models: [
        { value: "claude-opus-5-5", label: "Claude Opus 5.5" },
        { value: "claude-fable-5-2", label: "Claude Fable 5.2" },
        { value: "claude-mythos-5-2", label: "Claude Mythos 5.2" },
      ],
    },
  ]);
  localStorage.setItem("orb.harnessPick", JSON.stringify({ backend: "claudecode", model: "claude-fable-5-1", effort: "xhigh" }));
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "claude-fable-5-2", effort: "xhigh" });

  pick.setHarnessPick({ backend: "claudecode", model: "claude-fable-5-2", effort: "max" });
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "claude-fable-5-2", effort: "max" });

  pick.setHarnessPick({ backend: "claudecode", model: "claude-mythos-5-2", effort: "high" });
  expect(pick.effectivePick()).toEqual({ backend: "claudecode", model: "claude-mythos-5-2", effort: "high" });
});

it("bounds refreshNodeAntigravityModels retries with backoff instead of looping every 15s forever", async () => {
  vi.useFakeTimers();
  try {
    const apiMod = await import("../src/api");
    const spy = vi.spyOn(apiMod, "listNodeAntigravityModels").mockRejectedValue(
      new apiMod.ApiError(502, "remote node unreachable"),
    );
    const pick = await import("../src/harnessPick");

    await pick.refreshNodeAntigravityModels("ashur");
    expect(spy).toHaveBeenCalledTimes(1);

    await vi.advanceTimersByTimeAsync(15_000);
    expect(spy).toHaveBeenCalledTimes(2);

    await vi.advanceTimersByTimeAsync(45_000);
    expect(spy).toHaveBeenCalledTimes(3);

    await vi.advanceTimersByTimeAsync(120_000);
    expect(spy).toHaveBeenCalledTimes(4);

    // After the 3 bounded retries (initial + 3 retries = 4 calls), no infinite polling continues:
    await vi.advanceTimersByTimeAsync(600_000);
    expect(spy).toHaveBeenCalledTimes(4);
  } finally {
    vi.useRealTimers();
  }
});

it("maps Core-scoped OpenCode model picks (e.g. builtin/fast) to local provider IDs on this computer without mutating Core's pick", async () => {
  (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__ = {
    invoke: vi.fn(async (cmd: string) => {
      if (cmd === "local_agents_scan") {
        return [{ id: "opencode", bin: "opencode", path: "/usr/local/bin/opencode", installed: true, plan_supported: true }];
      }
      if (cmd === "local_opencode_models") {
        return [
          ["orbrouter/builtin/smart", "Routing — Smart"],
          ["orbrouter/builtin/fast", "Routing — Fast"],
        ];
      }
      return [];
    }),
  };
  const apiMod = await import("../src/api");
  vi.mocked(apiMod.listHarnessChoices).mockResolvedValueOnce([
    {
      backend: { id: "opencode", name: "OpenCode", native_plan: true },
      models: [
        { value: "builtin/smart", label: "Routing — smart" },
        { value: "builtin/fast", label: "Routing — fast" },
      ],
    },
  ]);
  localStorage.setItem("orb.harnessPick", JSON.stringify({ backend: "opencode", model: "builtin/fast" }));
  const localMod = await import("../src/localAgents");
  await localMod.refreshLocalAgents(true);
  await new Promise(r => setTimeout(r, 10));
  const pick = await import("../src/harnessPick");
  await pick.refreshHarnessChoices();
  expect(pick.effectivePick("local")).toEqual({ backend: "opencode", model: "orbrouter/builtin/fast", effort: undefined });
  expect(pick.effectivePick("core")).toEqual({ backend: "opencode", model: "builtin/fast", effort: undefined });

  // Reverse direction: a local OpenCode pick (`orbrouter/builtin/smart`) maps back to
  // Core/fleet `builtin/smart` instead of stranding mission launch validation.
  pick.setHarnessPick({ backend: "opencode", model: "orbrouter/builtin/smart" });
  expect(pick.effectivePick("local")).toEqual({ backend: "opencode", model: "orbrouter/builtin/smart", effort: undefined });
  expect(pick.effectivePick("core")).toEqual({ backend: "opencode", model: "builtin/smart", effort: undefined });
  expect(pick.effectivePick("ashur")).toEqual({ backend: "opencode", model: "builtin/smart", effort: undefined });
  delete (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__;
});

it("hides replaced models and upgrades new picks only on destinations offering the successor", async () => {
  const { modelPickerItems } = await import("../src/api");
  const pick = await import("../src/harnessPick");
  const models = ["gpt-6.1-sol", "gpt-6.1-terra", "gpt-6.2-sol"].map(value => ({ value, label: value }));
  const backend = { id: "codex", name: "Codex" };
  pick.setHarnessPick({ backend: "codex", model: models[0].value, effort: "high" });
  pick.setRemoteHarnessChoices([{ backend, models }]);
  expect(modelPickerItems(models, "codex").map(m => m.id)).toEqual(["gpt-6.1-terra", "gpt-6.2-sol"]);
  expect(pick.effectivePick()).toMatchObject({ model: "gpt-6.2-sol", effort: "high" });
  pick.setRemoteHarnessChoices([{ backend, models: models.slice(0, 2) }]);
  expect(pick.effectivePick()?.model).toBe("gpt-6.1-sol");
  const qualified = ["anthropic/claude-opus-5", "custom/claude-opus-5-5", "builtin/fast"];
  const items = (ids: string[]) => modelPickerItems(ids.map(value => ({ value, label: value })), "opencode").map(m => m.id);
  expect(items(qualified)).toEqual(qualified);
  expect(items([...qualified, "anthropic/claude-opus-5-6"])).toEqual([...qualified.slice(1), "anthropic/claude-opus-5-6"]);
  expect(items(["anthropic/claude-sonnet-4-6", "anthropic/claude-sonnet-5-5", "anthropic/claude-sonnet-5-6"])).toEqual(["anthropic/claude-sonnet-5-6"]);
  expect(items([...qualified, "anthropic/claude-opus-5-5"])).toEqual([...qualified.slice(1), "anthropic/claude-opus-5-5"]);
});
