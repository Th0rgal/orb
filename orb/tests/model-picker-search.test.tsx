import { cleanup, fireEvent, render } from "@solidjs/testing-library";
import { afterEach, describe, expect, it, vi } from "vitest";
import { modelPickerItems, type BackendModelOption } from "../src/api";
import { Picker } from "../src/Picker";

afterEach(cleanup);

const opencodeModels: BackendModelOption[] = [
  { value: "builtin/smart", label: "Routing — Smart" },
  { value: "builtin/assistant", label: "Routing — Assistant (Hermes)" },
  { value: "minimax/MiniMax-M4", label: "MiniMax — MiniMax-M4" },
  { value: "xai/grok-4.7", label: "xAI — Grok 4.7" },
];

describe("OpenCode model picker searchOnly filtering", () => {
  it("shows only fallback chains initially, then searches across all models when typing", () => {
    const onSelect = vi.fn();
    const items = modelPickerItems(opencodeModels, "opencode");
    const view = render(() => (
      <Picker
        label="Models"
        searchLabel="Search models"
        items={items}
        selected="builtin/assistant"
        onSelect={onSelect}
        onClose={() => {}}
      />
    ));

    const optionLabels = () =>
      Array.from(document.body.querySelectorAll<HTMLElement>('[role="option"]')).map((el) => el.textContent?.replace("✓", "").trim());

    expect(optionLabels()).toEqual(["Smart", "Assistant (Hermes)"]);

    const input = document.body.querySelector<HTMLInputElement>('[role="combobox"]')!;
    fireEvent.input(input, { target: { value: "minim" } });
    expect(optionLabels()).toEqual(["MiniMax-M4"]);

    fireEvent.click(document.body.querySelector<HTMLElement>('[role="option"]')!);
    expect(onSelect).toHaveBeenCalledWith("minimax/MiniMax-M4");
  });

  it("keeps the currently selected direct model visible in the initial list", () => {
    const items = modelPickerItems(opencodeModels, "opencode");
    render(() => (
      <Picker
        label="Models"
        searchLabel="Search models"
        items={items}
        selected="minimax/MiniMax-M4"
        onSelect={() => {}}
        onClose={() => {}}
      />
    ));

    const optionLabels = Array.from(document.body.querySelectorAll<HTMLElement>('[role="option"]')).map((el) =>
      el.textContent?.replace("✓", "").trim(),
    );
    expect(optionLabels).toEqual(["Smart", "Assistant (Hermes)", "MiniMax-M4"]);
  });

  it("shows direct models initially when no fallback chains exist", () => {
    const directOnly = opencodeModels.filter((m) => !m.label.startsWith("Routing — "));
    const items = modelPickerItems(directOnly, "opencode");
    expect(items.every((item) => !item.searchOnly)).toBe(true);
  });

  it("shows Google AI Ultra plan models immediately under their own group for OpenCode and Pi", () => {
    for (const [backend, planId] of [
      ["opencode", "google-ai-plan/gemini-4-neon"],
      ["pi", "google-ai-ultra/gemini-4-neon"],
    ] as const) {
      cleanup();
      const models: BackendModelOption[] = [
        ...opencodeModels,
        {
          value: planId,
          label: "Gemini 4 Neon · Google AI Ultra plan",
          description: "Google's Unpaid Services terms apply",
        },
      ];
      const items = modelPickerItems(models, backend);
      const planItem = items.find((i) => i.id === planId);
      expect(planItem).toMatchObject({
        id: planId,
        label: "Gemini 4 Neon",
        group: "Google AI Ultra",
      });
      expect(planItem?.searchOnly).toBeUndefined();

      render(() => (
        <Picker
          label="Models"
          searchLabel="Search models"
          items={items}
          selected="builtin/smart"
          onSelect={() => {}}
          onClose={() => {}}
        />
      ));

      const optionTexts = () =>
        Array.from(document.body.querySelectorAll<HTMLElement>('[role="option"]')).map((el) =>
          el.textContent?.replace("✓", "").trim(),
        );
      expect(optionTexts().some((t) => t?.includes("Gemini 4 Neon"))).toBe(true);

      const input = document.body.querySelector<HTMLInputElement>('[role="combobox"]')!;
      fireEvent.input(input, { target: { value: "neon" } });
      expect(optionTexts().some((t) => t?.includes("Gemini 4 Neon"))).toBe(true);
    }
  });
});
