import { describe, expect, it } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/inbox-classification.json";
import {
  classifyInboxMission,
  readyArchiveCandidateIds,
  type InboxItem,
} from "../src/inboxModel";
import type { Mission } from "../src/api";

const mission = (status: string): Mission =>
  ({ id: "m", status, title: "t", created_at: "2026-10-07T11:00:00Z", updated_at: "2026-10-07T11:30:00Z", history: [] }) as unknown as Mission;

describe("shared Inbox classification (zero noise)", () => {
  for (const c of fixture.classification) {
    it(c.name, () => {
      const interaction = c.interaction
        ? { callId: "c", toolName: "AskUserQuestion", remote: false, kind: "question" as const, prompt: "Pick one", options: [] }
        : undefined;
      expect(classifyInboxMission(mission(c.status), interaction, {}, undefined, c.summary)).toBe(c.expected);
    });
  }
  for (const c of fixture.archiveRead) {
    it(`archiveRead: ${c.name}`, () => {
      expect(readyArchiveCandidateIds(c.items as unknown as InboxItem[])).toEqual(c.expected);
    });
  }
});
