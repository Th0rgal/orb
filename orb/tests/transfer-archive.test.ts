// Spec: docs/specs/harness-transfer-archive.md.
import fixture from "../../shared/orb-spec/fixtures/transfer-archive-refusal.json";
import { afterEach, expect, it, vi } from "vitest";
import * as api from "../src/api";
import { putTransfer, resetTransfersForTest, retryTransferArchive, transferArchiveRefusal, transferForSource } from "../src/forkTransfer";
import { clearToasts } from "../src/toast";

const source = { id: "source", title: "Coordinator", backend: "codex", status: "interrupted", history: [], created_at: "", updated_at: "" } as api.Mission;
const destination = { ...source, id: "destination", backend: "antigravity", status: "awaiting_user", tags: ["fork-of:source"] } as api.Mission;
const refusal = (body: Record<string, unknown>) => new api.ApiError(409, JSON.stringify({ error: "mission_running", message: "Stop the mission before changing its status.", ...body }));

/** A transfer whose destination has started; the source is `status` on Core until it is stopped. */
function startedTransfer(status: string) {
  const core = { status };
  vi.spyOn(api, "getMission").mockImplementation(async (id: string) => id === "destination" ? destination : { ...source, status: core.status });
  const stop = vi.spyOn(api, "cancelMission").mockImplementation(async () => { core.status = "interrupted"; return undefined as never; });
  putTransfer({ sourceId: "source", targetSignature: "sig", payload: { backend: "antigravity", model_override: "", model_effort: "", idempotency_key: "k" }, stage: "running", archiveState: "idle", destination });
  return { core, stop };
}

afterEach(() => {
  resetTransfersForTest();
  clearToasts();
  vi.restoreAllMocks();
});

it("describes an archive refusal like the shared fixture", () => {
  for (const c of fixture.cases) {
    expect(transferArchiveRefusal(c.status, c.detail) ?? null, c.name).toBe(c.message);
  }
});

it("names the destination as the successor when archiving the source", async () => {
  startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(true);
  expect(archive.mock.calls).toEqual([["source", "destination"]]);
});

it("stops the source again and retries once when a child's completion re-woke it before the archive", async () => {
  const { core, stop } = startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission")
    .mockImplementationOnce(async () => { core.status = "active"; throw refusal({ blocking_mission_ids: ["source"], blocking_count: 1, source_blocking: true }); })
    .mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(true);
  expect(stop).toHaveBeenCalledOnce();
  expect(archive.mock.calls).toEqual([["source", "destination"], ["source", "destination"]]);
  expect(transferForSource("source")).toMatchObject({ archiveState: "archived", error: undefined });
});

it("stops a source that is already running again before asking Core to archive it", async () => {
  const { stop } = startedTransfer("active");
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(true);
  expect(stop).toHaveBeenCalledOnce();
  expect(archive).toHaveBeenCalledOnce();
});

it("says what is still running when the retry is refused too", async () => {
  startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission").mockRejectedValue(refusal({ blocking_mission_ids: ["w1", "w2"], blocking_count: 2, source_blocking: false }));
  expect(await retryTransferArchive("source")).toBe(false);
  expect(archive).toHaveBeenCalledTimes(2);
  expect(transferForSource("source")).toMatchObject({ archiveState: "failed", error: "2 child missions of the original conversation are still running." });
});

it("does not retry an archive that failed for another reason", async () => {
  const { stop } = startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission").mockRejectedValue(new Error("Archive offline"));
  expect(await retryTransferArchive("source")).toBe(false);
  expect(archive).toHaveBeenCalledOnce();
  expect(stop).not.toHaveBeenCalled();
  expect(transferForSource("source")?.error).toBe("Archive offline");
});
