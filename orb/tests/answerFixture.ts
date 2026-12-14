import type { MissionOpenBundle } from "../src/stream";

export const ref = {
  version: 1, mission: "m", job: "j", projection: "events", epoch: "9007199254740993",
  generation: "5", after: "0", through: "84", terminal: "94", message: "93", outcome: "text",
};
export const page = {
  protocol: 1, mission: { id: "m", run_generation: 5 }, events: [], recovery: ref, page_max_seq: 84,
} as MissionOpenBundle;
export const raw = {
  id: 2, mission_id: "m", sequence: 93, event_type: "assistant_message", timestamp: "", content: "Saved",
  metadata: { answer_generation: "5", answer_job: "j" },
};
