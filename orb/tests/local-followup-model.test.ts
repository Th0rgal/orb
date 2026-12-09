import { expect, it, vi } from "vitest";
import type { Mission } from "../src/api";
const calls = vi.hoisted(() => ({ validate: vi.fn(), materialize: vi.fn() }));
vi.mock("../src/cyberAccess", () => ({ getCyber: async () => ({ mode: "off" }), requireCyberSupport: calls.validate }));
vi.mock("../src/localFolder", () => ({
  followProjectFolder: async () => ({ binding: { harness: "codex", model: "default", cwd: "/local", bin: "/codex" } }),
  seededPrompt: (text: string) => text,
}));
vi.mock("../src/localAgents", () => ({
  bindWorkspace: (text: string) => text, materializeMentions: calls.materialize, prepareProjectSkills: vi.fn(), writeLocalFiles: vi.fn(),
}));
vi.mock("../src/imageAttachments", () => ({ imagePrompt: (text: string) => text, stageLocalImages: async () => [] }));
import { prepareLocalFollowup } from "../src/localFollowup";

it("returns the validated model even when the mission changes during preparation", async () => {
  const mission = { id: "local", project: "project", model_override: "chosen" } as Mission;
  calls.materialize.mockImplementation(async () => {
    mission.model_override = "newer";
    return { prompt: "draft", files: [] };
  });
  const result = await prepareLocalFollowup(mission, "draft", [], []);
  expect(calls.validate).toHaveBeenCalledWith(expect.objectContaining({ model: "chosen" }));
  expect(result.model).toBe("chosen");
});
