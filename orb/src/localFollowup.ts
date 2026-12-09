import type { Mission } from "./api";
import type { AttachChip } from "./attach";
import { getCyber, requireCyberSupport } from "./cyberAccess";
import { EMPTY_GOAL_ERROR, goalDraft } from "./goal";
import { imagePrompt, stageLocalImages, type DraftImage } from "./imageAttachments";
import { bindWorkspace, materializeMentions, prepareProjectSkills, writeLocalFiles } from "./localAgents";
import { followProjectFolder, seededPrompt } from "./localFolder";

/** Prepare a local turn without enqueueing it; the composer rechecks the mission before delivery. */
export async function prepareLocalFollowup(mission: Mission, text: string, chips: AttachChip[], images: DraftImage[]) {
  const project = mission.project;
  if (!project) throw new Error("This mission has no project, so its files cannot be copied. Your draft is kept.");
  const next = await followProjectFolder(mission.id, project);
  const binding = next?.binding;
  if (!binding) throw new Error("This session runs on the computer that started it. Your draft is kept.");
  const model = mission.model_override ?? binding.model;
  if (binding.harness === "codex") {
    const goal = goalDraft(text);
    if (goal.kind === "empty") throw new Error(EMPTY_GOAL_ERROR);
    const cyber = await getCyber(mission.id);
    await requireCyberSupport({ model: model ?? "", mode: cyber.mode, remote: false, goal: goal.kind === "goal" });
  }
  const [plan, , imagePaths] = await Promise.all([
    materializeMentions(project, text, chips).then(async plan => {
      if (plan.files.length) await writeLocalFiles(binding.cwd, plan.files);
      return plan;
    }),
    prepareProjectSkills(project, binding.cwd, binding.harness, binding.bin),
    stageLocalImages(binding.cwd, images),
  ]);
  const sent = seededPrompt(imagePrompt(bindWorkspace(plan.prompt, binding.cwd), imagePaths, images), next?.seed);
  return { binding, model, sent, imagePaths, seed: next?.seed };
}
