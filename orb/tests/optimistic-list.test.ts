import { expect, it } from "vitest";
import { createRoot } from "solid-js";
import { createOptimisticList, overlapsDeliveredTurn, activeDeliveredText } from "../src/mission/optimisticList";

type Row = { id: string; text: string; waiting: boolean; failed?: boolean };
const list = () => createRoot(() => createOptimisticList<Row>());

it("keeps one entry per id and replaces it in place", () => {
  const l = list();
  l.upsert({ id: "a", text: "one", waiting: false });
  l.upsert({ id: "b", text: "two", waiting: true });
  l.upsert({ id: "a", text: "one, edited", waiting: false });
  expect(l.items().map(r => `${r.id}:${r.text}`)).toEqual(["a:one, edited", "b:two"]);
  expect(l.first()?.id).toBe("a");
});

it("drops entries only once their canonical id is visible", () => {
  const l = list();
  l.upsert({ id: "a", text: "one", waiting: false });
  l.upsert({ id: "b", text: "two", waiting: false });
  const before = l.items();
  expect(l.reconcile(new Set(["x"]))).toBe(false);
  expect(l.items()).toBe(before);
  expect(l.reconcile(new Set(["a"]))).toBe(true);
  expect(l.items().map(r => r.id)).toEqual(["b"]);
});

it("marks failures and retains failed entries after a batch settles", () => {
  const l = list();
  l.replaceAll([{ id: "a", text: "one", waiting: false }, { id: "b", text: "two", waiting: false }]);
  l.setFailed(["b"], true);
  const sent = new Set(["a", "b"]);
  l.retain(r => !sent.has(r.id) || !!r.failed);
  expect(l.items()).toEqual([{ id: "b", text: "two", waiting: false, failed: true }]);
  expect(l.inFlightOtherThan("b")).toBe(false);
  l.setFailed("b", false);
  expect(l.inFlightOtherThan("x")).toBe(true);
});

it("preserves unrelated failed and concurrent entries through Send now", () => {
  const entries = list();
  const prior = [{ id: "failed", text: "A", waiting: false, failed: true }, { id: "pending", text: "B", waiting: true }];
  prior.forEach(entries.upsert);
  entries.replaceAll([{ id: "queue", text: "C", waiting: false }]);
  entries.retain(item => item.id !== "queue");
  expect(entries.items()).toEqual(prior);
});

it("keeps a recovered send available without repeating the delivered bubble", () => {
  const recovered = { failed: true, journal: "mission", text: "hello", staged: "hello", images: [] };
  expect(overlapsDeliveredTurn(recovered, "hello")).toBe(true);
  expect(overlapsDeliveredTurn({ ...recovered, attached: true }, "hello")).toBe(false);
  expect(overlapsDeliveredTurn(recovered, "other")).toBe(false);
  expect(overlapsDeliveredTurn({ ...recovered, failed: false }, "hello")).toBe(false);
  expect(overlapsDeliveredTurn({ ...recovered, images: [{}] }, "hello")).toBe(false);
});

it("limits overlap to a running unfinished text-only turn", () => {
  const user = { kind: "user", key: "a", text: "continue" } as const;
  expect(activeDeliveredText([user], false)).toBeUndefined();
  expect(activeDeliveredText([user, { kind: "text", key: "b", text: "done", live: false }], true)).toBeUndefined();
  expect(activeDeliveredText([{ ...user, attached: true }], true)).toBeUndefined();
  expect(activeDeliveredText([user, { ...user, queued: true, text: "next" }], true)).toBe("continue");
});
