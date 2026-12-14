import { expect, it } from "vitest";
import { confirmsSend, reconcileSend } from "../src/sendReconciliation";
import { hashFollowupMsgIdU64 } from "../src/followupQueueState";
import { followupAfterTerminal } from "../src/missionSnapshot";

const a = { scope: "account/mission", id: "a", revision: 1n << 53n };
const b = { ...a, id: "b", revision: a.revision + 1n };

it("requires exact scope and ID, including IDs aliased by the legacy hash", () => {
  expect(hashFollowupMsgIdU64("AB")).toBe(hashFollowupMsgIdU64("\u4241"));
  expect(confirmsSend(a.scope, "AB", "\u4241")).toBe(false);
  expect(confirmsSend(a.scope, "a", " a ")).toBe(false);
  expect(confirmsSend(a.scope, "", "")).toBe(false);
  expect(confirmsSend("", "a", "a")).toBe(false);
  expect(reconcileSend(a, "pending", { kind: "confirmed", key: { ...a, scope: "other/mission" } }, a))
    .toEqual({ phase: "pending", clear: false });
});

it("settles only one identical send and preserves its replacement through late evidence", () => {
  const confirm = { kind: "confirmed", key: a } as const;
  const conflict = reconcileSend(a, "pending", { kind: "uncertain", key: a }, a);
  expect(conflict).toEqual({ phase: "uncertain", clear: false });
  const refused = reconcileSend(a, conflict.phase, { kind: "refused", key: a }, a);
  expect(refused).toEqual({ phase: "rejected", clear: false });
  const late = reconcileSend(a, refused.phase, confirm, b);
  expect(late).toEqual({ phase: "accepted", clear: false });
  expect(reconcileSend(b, "pending", confirm, b)).toEqual({ phase: "pending", clear: false });
  expect(reconcileSend(a, late.phase, confirm, a)).toEqual(late);
  expect(reconcileSend(a, late.phase, { kind: "refused", key: a }, a)).toEqual(late);
  expect(reconcileSend(a, "pending", confirm, a)).toEqual({ phase: "accepted", clear: true });
});

it("does not discard a keyed draft on a later equal-text terminal snapshot", () => {
  const drafts = [a, b].map(({ id }) => ({ id, content: "same", postedAt: 20, acknowledged: false }));
  const visible = (id?: string) => drafts.map(d => followupAfterTerminal(d, 22, [{ id, at: 21, content: "same" }]));
  expect(visible()).toEqual(["not_sent", "not_sent"]);
  expect(visible("other")).toEqual(["not_sent", "not_sent"]);
  expect(visible("a")).toEqual(["discard", "not_sent"]);
});
