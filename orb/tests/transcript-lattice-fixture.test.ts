import { expect, it } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/transcript-lattice.json";
import type { StreamEvent } from "../src/stream";
import { join, joinContext, spineRows, type ContextUsage } from "../src/transcriptLattice";

/** One tool row at a fixture detail rank: 0 absent, 1 spine, 2 truncated, 3 full. */
function rows(rank: number): StreamEvent[] {
  if (rank === 0) return [];
  const row: StreamEvent = { type: "tool_result", sequence: 1,
    data: { tool_call_id: "tool:1", content: "detail " + rank, ...(rank === 2 ? { truncated: true } : {}) } };
  return rank === 1 ? spineRows([row]) : [row];
}

const rankOf = (events: StreamEvent[]) =>
  events.length === 0 ? 0 : events[0].spine ? 1 : events[0].data.truncated ? 2 : 3;

it("replays the shared transcript lattice trace that Lean and Android replay", () => {
  expect(fixture.frames).toHaveLength(fixture.expectedUsed.length);
  let context: ContextUsage | undefined;
  let content: StreamEvent[] = [];
  let resets = 0;
  fixture.frames.forEach((frame, i) => {
    const [epoch, revision, used_tokens, limit_tokens] = frame.context;
    if (context && epoch > context.epoch) {
      expect(rankOf(content)).toBe(fixture.expectedDetailBeforeReset);
      content = [];
      resets++;
    }
    if (!context || epoch >= context.epoch) {
      const before = rankOf(content);
      content = join(content, rows(frame.detail));
      expect(rankOf(content)).toBeGreaterThanOrEqual(before);
    }
    context = joinContext(context, { epoch, revision, used_tokens, limit_tokens });
    expect(context?.used_tokens, frame.source).toBe(fixture.expectedUsed[i]);
  });
  expect(resets).toBe(1);
});
