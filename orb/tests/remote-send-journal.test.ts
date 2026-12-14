import { beforeEach, expect, it, vi } from "vitest";
import { captureQueueRetirement, observeQueueSettlement, queueSettlementNotifier, retireQueueTransferBySource, prepareQueueTransfer, recoverRemoteSends, remoteSendScope, reserveRemoteSend, retireRemoteSend, type RemoteSend } from "../src/mission/remoteSendJournal";

const fixture = vi.hoisted(() => ({ account: "one", endpoint: "https://one.test", records: new Map<string, RemoteSend[]>() }));
vi.mock("../src/api", () => ({
  authModeState: () => "multi_user",
  connectionVersion: () => 1,
  currentUser: () => ({ id: fixture.account }),
  getApiUrl: () => fixture.endpoint,
}));
vi.mock("../src/composerDrafts", () => ({
  readSideThread: async (scope: string) => fixture.records.get(scope),
  updateSideThread: async (scope: string, change: (rows?: RemoteSend[]) => RemoteSend[] | undefined) => {
    const next = change(fixture.records.get(scope));
    if (next) fixture.records.set(scope, structuredClone(next));
  },
}));
const row: RemoteSend = { id: crypto.randomUUID(), text: "same", staged: "same with an image", chips: [] };
beforeEach(() => {
  fixture.account = "one";
  fixture.endpoint = "https://one.test";
  fixture.records.clear();
});
it("never loads another endpoint, user, or mission's journal", async () => {
  const scope = remoteSendScope("m")!;
  await reserveRemoteSend(scope, row, false);
  expect(await recoverRemoteSends(remoteSendScope("different")!)).toEqual([]);
  fixture.account = "";
  expect(remoteSendScope("m")).toBeUndefined();
  fixture.account = "two";
  expect(await recoverRemoteSends(remoteSendScope("m")!)).toEqual([]);
  fixture.account = "one";
  fixture.endpoint = "https://two.test";
  expect(await recoverRemoteSends(remoteSendScope("m")!)).toEqual([]);
});
it("rejects changed payloads and stale retries even after an identical later send", async () => {
  const scope = remoteSendScope("m")!;
  const second = { ...row, id: crypto.randomUUID() };
  await reserveRemoteSend(scope, row, false);
  await reserveRemoteSend(scope, second, false);
  await expect(reserveRemoteSend(scope, { ...row, staged: "different" }, true)).rejects.toThrow("reuse");
  await retireRemoteSend(scope, row.id, second.id);
  expect(await recoverRemoteSends(scope)).toEqual([row, second]);
  await retireRemoteSend(scope, row.id, row.id);
  expect(await reserveRemoteSend(scope, row, true)).toBeUndefined();
  expect(await recoverRemoteSends(scope)).toEqual([second]);
  await retireRemoteSend(scope, second.id, null);
  expect(await recoverRemoteSends(scope)).toEqual([]);
});
it("keeps a Send now reservation blocked until removal and reuses its separate ID", async () => {
  const scope = remoteSendScope("m")!;
  const { release } = await prepareQueueTransfer(scope, "queued-id", "original", []);
  const [reservation] = await recoverRemoteSends(scope);
  expect(reservation.id).not.toBe("queued-id");
  await expect(reserveRemoteSend(scope, reservation, true)).rejects.toThrow("queue still owns");
  const { release: releaseAgain } = await prepareQueueTransfer(scope, "queued-id", "original", []);
  expect((await release()).id).toBe(reservation.id);
  await expect(releaseAgain()).rejects.toThrow("changed");
  await expect(prepareQueueTransfer(scope, "queued-id", "original", [])).rejects.toThrow("already removed");
  expect((await reserveRemoteSend(scope, reservation, true))?.id).toBe(reservation.id);
});

it("retires only blocked reservations belonging to the settled queue source", async () => {
  const scope = remoteSendScope("m")!;
  const transfer = await prepareQueueTransfer(scope, "a", "same", []);
  const [reservation] = await recoverRemoteSends(scope);
  const { release } = await prepareQueueTransfer(scope, "b", "same", []);
  const released = await release();
  await retireQueueTransferBySource(remoteSendScope("other")!, "a", reservation.id);
  await retireQueueTransferBySource(scope, "b", released.id);
  expect(await recoverRemoteSends(scope)).toHaveLength(2);
  await transfer.retire();
  expect(await recoverRemoteSends(scope)).toEqual([released]);
});

it("notifies only the current owner of the captured journal scope", () => {
  const scope = remoteSendScope("m")!;
  const notify = queueSettlementNotifier(scope)!;
  const old = vi.fn(), current = vi.fn(), foreign = vi.fn();
  observeQueueSettlement(scope, old)();
  const dispose = observeQueueSettlement(scope, current);
  fixture.account = "two";
  const disposeForeign = observeQueueSettlement(remoteSendScope("m")!, foreign);
  try {
    notify();
    expect(current).toHaveBeenCalledOnce();
    expect(old).not.toHaveBeenCalled();
    expect(foreign).not.toHaveBeenCalled();
  } finally {
    dispose();
    disposeForeign();
  }
});

it("refreshes a replacement observer only after a blocked source is retired", async () => {
  const scope = remoteSendScope("m")!;
  const transfer = await prepareQueueTransfer(scope, "queued-id", "original", []);
  const retiring = transfer.retire();
  const refresh = vi.fn(() => recoverRemoteSends(scope));
  const stop = observeQueueSettlement(scope, refresh);
  try {
    await retiring;
    await transfer.retire();
    expect(refresh).toHaveBeenCalledOnce();
    await expect(refresh.mock.results[0].value).resolves.toEqual([]);
  } finally {
    stop();
  }
});

it("a late source result cannot delete the replacement for an edited queue row", async () => {
  const scope = remoteSendScope("m")!;
  const original = await prepareQueueTransfer(scope, "source", "original", []);
  const cancel = await captureQueueRetirement(scope, "source");
  expect(cancel).toBeDefined();
  const replacement = await prepareQueueTransfer(scope, "source", "edited", []);
  const refresh = vi.fn(), stop = observeQueueSettlement(scope, refresh);
  try {
    await cancel!();
    await original.retire();
    expect(refresh).not.toHaveBeenCalled();
    const row = await replacement.release();
    await replacement.retire();
    expect(await recoverRemoteSends(scope)).toEqual([row]);
    await retireRemoteSend(scope, row.id, "foreign");
    expect(refresh).not.toHaveBeenCalled();
    await retireRemoteSend(scope, row.id, row.id);
    await retireRemoteSend(scope, row.id, row.id);
    expect(refresh).toHaveBeenCalledOnce();
    expect(refresh).toHaveBeenCalledWith(row.id);
    expect(await recoverRemoteSends(scope)).toEqual([]);
  } finally { stop(); }
});
