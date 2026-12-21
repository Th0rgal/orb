import * as forkApi from "../src/forkApi";
// Spec: docs/specs/harness-transfer-archive.md.
import fixture from "../../shared/orb-spec/fixtures/transfer-archive-refusal.json";
import { afterEach, expect, it, vi } from "vitest";
import * as api from "../src/api";
import { dismissChangedTransfer, transferScope, restoreTransfer, putTransfer, resetTransfersForTest, retryTransferArchive, transferArchiveRefusal, transferForSource } from "../src/forkTransfer";
import { clearToasts } from "../src/toast";

const source = { id: "source", state_revision: 20, run_generation: 4, title: "Coordinator", backend: "codex", status: "interrupted", history: [], created_at: "", updated_at: "" } as api.Mission;
const destination = { ...source, id: "destination", backend: "antigravity", status: "awaiting_user", tags: ["fork-of:source"] } as api.Mission;
const intent = { backend: "antigravity", model_override: "" };
const refusal = (body: Record<string, unknown>) => new api.ApiError(409, JSON.stringify({ error: "mission_running", message: "Stop the mission before changing its status.", ...body }));

/** A transfer whose destination has started; the source is `status` on Core until it is stopped. */
function startedTransfer(status: string) {
  const core = { ...source, status };
  vi.spyOn(api, "getMission").mockImplementation(async (id: string) => id === "destination" ? destination : { ...core });
  const stop = vi.spyOn(forkApi, "cancelTransferSource").mockImplementation(async () => {
    Object.assign(core, {status:"interrupted", state_revision:22, run_generation:5});
    return api.transferFence(core);
  });
  putTransfer({ fence: api.transferFence(source), sourceId: "source", targetSignature: "sig", payload: { backend: "antigravity", model_override: "", model_effort: "", id: destination.id, idempotency_key: destination.id }, stage: "running", archiveState: "idle", destination });
  return { core, stop };
}

afterEach(() => {
  resetTransfersForTest();
  localStorage.clear();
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
  expect(archive.mock.calls).toEqual([["source", "destination", api.transferFence(source), intent]]);
});

it("stops the source again and retries once when a child's completion re-woke it before the archive", async () => {
  const { core, stop } = startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission")
    .mockImplementationOnce(async () => { core.status = "active"; throw refusal({ blocking_mission_ids: ["source"], blocking_count: 1, source_blocking: true }); })
    .mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(true);
  expect(stop).toHaveBeenCalledOnce();
  expect(archive.mock.calls).toEqual([["source", "destination", api.transferFence(source), intent], ["source", "destination", api.transferFence(core), intent]]);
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

it.each(["transfer_source_changed", "transfer_lineage_conflict", "mission_running"])(
  "never cancels a replacement generation or hides the source after %s", async error => {
    const { stop } = startedTransfer("interrupted");
    const fresh = vi.mocked(api.getMission);
    const archive = vi.spyOn(api, "archiveMission").mockImplementation(async () => {
      fresh.mockResolvedValue({ ...source, status: "active", state_revision: 21, run_generation: 5 });
      throw new api.ApiError(409, JSON.stringify({error, source_blocking: true, blocking_count: 1}));
    });
    const hidden = vi.fn();
    window.addEventListener("orb:mission-archived", hidden);
    try {
      expect(await retryTransferArchive("source")).toBe(false);
      expect(fresh).toHaveBeenCalledTimes(2);
      expect(await retryTransferArchive("source")).toBe(false);
      expect(stop).not.toHaveBeenCalled();
      expect(hidden).not.toHaveBeenCalled();
      expect(archive.mock.calls).toEqual([["source", "destination", api.transferFence(source), intent]]);
    } finally { window.removeEventListener("orb:mission-archived", hidden); }
  },
);

it("replays the exact original stopped version after a lost response and restart, even if acknowledged", async () => {
  startedTransfer("interrupted");
  const archive = vi.spyOn(api, "archiveMission").mockRejectedValueOnce(new Error("lost")).mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(false);
  resetTransfersForTest();
  vi.mocked(api.getMission).mockResolvedValue({ ...source, status: "acknowledged", state_revision: 21,
    run_generation: 5, superseded_by_mission_id: destination.id });
  restoreTransfer("source");
  expect(await retryTransferArchive("source")).toBe(true);
  expect(archive.mock.calls).toEqual(Array(2).fill(["source", "destination", api.transferFence(source), intent]));
  resetTransfersForTest();
  restoreTransfer("source");
  expect(transferForSource("source")).toBeUndefined();
});

it("does not publish an in-flight receipt after another attempt replaced it", async () => {
  startedTransfer("interrupted");
  const next = { ...transferForSource("source")!, destination: { ...destination, id: "other" } };
  vi.spyOn(api, "archiveMission").mockImplementation(async () => { putTransfer(next); });
  expect(await retryTransferArchive("source")).toBe(false);
  expect(transferForSource("source")).toBe(next);
});

it.each([null, undefined, -1, 1.1, "7", Number.MAX_SAFE_INTEGER+1])("refuses a missing or inexact version %s", value => {
  expect(() => api.transferFence({ ...source, state_revision:value as number })).toThrow();
  expect(() => api.transferFence({ ...source, run_generation:value as number })).toThrow();
});

it.each([undefined, "other"])("rejects an acknowledged source without the committed link to the destination (%s)", async link => {
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockResolvedValueOnce(Response.json({ ok:true, mission_id:source.id, status:"acknowledged" }))
    .mockResolvedValueOnce(Response.json({ ...source,status:"acknowledged",superseded_by_mission_id:link,state_revision:21,run_generation:5 }));
  await expect(api.archiveMission(source.id,destination.id,api.transferFence(source), intent)).rejects.toThrow("no matching handoff");
  expect(fetcher).toHaveBeenCalledTimes(2);
});

it.each([4, 5])("accepts a matching confirmed receipt after generation 4 becomes %i", async run_generation => {
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockResolvedValueOnce(Response.json({ ok:true, mission_id:source.id, status:"acknowledged" }))
    .mockResolvedValueOnce(Response.json({ ...source,status:"acknowledged",superseded_by_mission_id:destination.id,state_revision:21,run_generation }));
  await api.archiveMission(source.id,destination.id,api.transferFence(source), intent);
  expect(JSON.parse(String(fetcher.mock.calls[0][1]?.body))).toEqual({
    durable:true,status:"acknowledged",successor_mission_id:destination.id,expected_state_revision:20,expected_run_generation:4,expected_successor_backend:"antigravity",
  });
});

it("restores only the matching account's pending handoff and never stores history", () => {
  startedTransfer("interrupted");
  const original = transferForSource("source")!;
  putTransfer({ ...original, destination:{ ...destination,title:"private conversation",history:[{role:"user",content:"private prompt"}] } });
  expect(JSON.stringify(localStorage)).not.toContain("private");
  resetTransfersForTest();
  const url = vi.spyOn(api,"getApiUrl").mockReturnValue("https://other.invalid");
  restoreTransfer("source");
  expect(transferForSource("source")).toBeUndefined();
  url.mockRestore();
  restoreTransfer("source");
  expect(transferForSource("source")?.destinationId).toBe(destination.id);
});

it.each([
  ["source", "chosen", true], ["other", "chosen", false], ["source", "different", false],
] as const)("checks existing fork identity before recovering a duplicate (%s, %s)", async (parent, model, matches) => {
  const request = { id:destination.id, backend:"antigravity", model_override:"chosen", model_effort:"", idempotency_key:destination.id };
  const existing = { ...destination,parent_mission_id:parent,model_override:model };
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockResolvedValueOnce(Response.json({error:"mission_already_exists"},{status:409}))
    .mockResolvedValueOnce(Response.json(existing));
  const result = forkApi.forkMission(source.id, request);
  if (matches) await expect(result).resolves.toEqual(existing);
  else await expect(result).rejects.toThrow("does not match");
  expect(JSON.parse(String(fetcher.mock.calls[0][1]?.body))).toEqual(request);
  expect(fetcher.mock.calls[1][0]).toContain("/missions/destination?");
});

it("refuses a fork response that names another destination", async () => {
  vi.spyOn(globalThis,"fetch").mockResolvedValueOnce(Response.json(destination));
  await expect(forkApi.forkMission(source.id,{id:"requested",idempotency_key:"requested",backend:"antigravity",
    model_override:"",model_effort:""})).rejects.toThrow("different fork");
});

it.each(["transfer-stop","cloud/transfer-stop","transfer-archive"])("never falls back from %s on a rolled-back server", async route => {
  const fetcher = vi.spyOn(globalThis,"fetch").mockResolvedValue(new Response("unknown route",{status:404}));
  const request = route === "transfer-archive"
    ? api.archiveMission(source.id,destination.id,api.transferFence(source), intent)
    : forkApi.cancelTransferSource({...source, status:"active", backend:route.startsWith("cloud/") ? "cloud_hermes" : "codex"});
  await expect(request).rejects.toThrow("Transfer unavailable");
  expect(fetcher).toHaveBeenCalledOnce();
  expect(String(fetcher.mock.calls[0][0])).toContain(`/missions/source/${route}`);
});

it("persists only the confirmed re-stop version before a lost archive response", async () => {
  const {core} = startedTransfer("active");
  const archive = vi.spyOn(api,"archiveMission").mockRejectedValueOnce(new Error("offline")).mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(false);
  resetTransfersForTest();
  restoreTransfer("source");
  expect(transferForSource("source")?.fence).toEqual(api.transferFence(core));
  expect(await retryTransferArchive("source")).toBe(true);
  expect(archive.mock.calls[1]).toEqual(archive.mock.calls[0]);
});

it("retains the original pair after a conflicting re-stop receipt", async () => {
  const {stop} = startedTransfer("active");
  stop.mockResolvedValue({expected_state_revision:22,expected_run_generation:5});
  vi.mocked(api.getMission).mockResolvedValueOnce({...source,status:"active"})
    .mockResolvedValueOnce({...source,state_revision:23,run_generation:6});
  const archive = vi.spyOn(api,"archiveMission");
  expect(await retryTransferArchive("source")).toBe(false);
  expect(archive).not.toHaveBeenCalled();
  expect(transferForSource("source")?.fence).toEqual(api.transferFence(source));
});

it.each(["transfer_source_changed", "transfer_lineage_conflict"])(
  "dismisses only the reviewed %s and makes no remote changes", async code => {
    const { stop } = startedTransfer("interrupted");
    const archive = vi.spyOn(api, "archiveMission").mockRejectedValue(refusal({ error: code }));
    await retryTransferArchive("source");
    const expected = transferForSource("source")!;
    expect(await dismissChangedTransfer(expected)).toBe(true);
    restoreTransfer("source");
    expect(transferForSource("source")).toBeUndefined();
    expect(stop).not.toHaveBeenCalled();
    expect(archive).toHaveBeenCalledOnce();
  },
);

it("does not mistake a diagnostic or an unavailable version for a stale source", async () => {
  startedTransfer("interrupted");
  vi.spyOn(api, "archiveMission").mockRejectedValue(refusal({ error: "other", message: "transfer_source_changed" }));
  await retryTransferArchive("source");
  expect(await dismissChangedTransfer(transferForSource("source")!)).toBe(false);
  vi.mocked(api.getMission).mockResolvedValueOnce({ ...source, status: "active", state_revision: undefined });
  await retryTransferArchive("source");
  expect(await dismissChangedTransfer(transferForSource("source")!)).toBe(false);
  expect(localStorage.getItem(transferScope("source"))).toBeTruthy();
});

it.each(["memory", "storage"])("keeps a newer stop receipt in %s while dismissal is reading", async where => {
  startedTransfer("interrupted");
  vi.spyOn(api, "archiveMission").mockRejectedValue(refusal({ error: "transfer_source_changed" }));
  await retryTransferArchive("source");
  const expected = transferForSource("source")!;
  const key = transferScope("source");
  const fence = api.transferFence({ state_revision: 21, run_generation: 5 });
  vi.mocked(api.getMission).mockImplementationOnce(async () => {
    if (where === "memory") putTransfer({ ...expected, fence, archiveState: "idle" });
    else localStorage.setItem(key, JSON.stringify({ ...JSON.parse(localStorage.getItem(key)!), fence }));
    return source;
  });
  const result = dismissChangedTransfer(expected);
  if (where === "memory") expect(await result).toBe(false);
  else await expect(result).rejects.toThrow("Saved transfer changed");
  resetTransfersForTest();
  restoreTransfer("source");
  expect(transferForSource("source")?.fence).toEqual(fence);
});

it.each([
  [404, "successor_not_found", true], [403, "successor_owner_mismatch", true],
  [400, "successor_not_fork", true], [409, "successor_archived", true],
  [409, "successor_changed", true], [404, "successor_changed", false],
  [404, "unknown_route", false], [503, "successor_not_found", false],
] as const)("checks the exact status and error before releasing a refused successor (%s %s)", async (status, error, allowed) => {
  const { stop } = startedTransfer("interrupted");
  const fetcher = vi.spyOn(globalThis, "fetch").mockResolvedValue(Response.json({ error }, { status }));
  expect(await retryTransferArchive("source")).toBe(false);
  expect(await dismissChangedTransfer(transferForSource("source")!)).toBe(allowed);
  expect(!!localStorage.getItem(transferScope("source"))).toBe(!allowed);
  expect(stop).not.toHaveBeenCalled();
  const methods = fetcher.mock.calls.map(c => c[1]?.method ?? "GET");
  expect(methods.filter(m => m !== "GET")).toEqual(["POST"]);
  expect(methods.includes("GET")).toBe(status === 503);
});

it("passes explicit effort to the guarded successor check", async () => {
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockResolvedValueOnce(Response.json({ ok:true, mission_id:source.id, status:"acknowledged" }))
    .mockResolvedValueOnce(Response.json({ ...source,status:"acknowledged",superseded_by_mission_id:destination.id,state_revision:21,run_generation:5 }));
  await api.archiveMission(source.id,destination.id,api.transferFence(source), {...intent,model_effort:" High "});
  expect(JSON.parse(String(fetcher.mock.calls[0][1]?.body)).expected_successor_effort).toBe("high");
});

// Same account, same connection version. A different window renews the session
// and records a newer transfer while the old mutation is awaiting its 401.
it.each(["archive", "stop", "cloud stop", "fork"])("never replays a superseded %s on renewal", async phase => {
  localStorage.setItem("orb.jwt", "orb-jwt-v2:u1:admin:1:100.mac");
  const key = transferScope(source.id);
  if (phase === "archive") startedTransfer("interrupted");
  const newer = JSON.stringify({ destinationId: "new", fence: api.transferFence(source) });
  const wire = vi.spyOn(globalThis, "fetch").mockImplementation(async () => {
    localStorage.setItem(key, newer);
    localStorage.setItem("orb.jwt", "orb-jwt-v2:u1:admin:1:200.mac");
    return new Response("mock", { status: 401 });
  });
  if (phase === "archive") expect(await retryTransferArchive(source.id)).toBe(false);
  else {
    const action = phase === "fork"
      ? forkApi.forkMission(source.id, { ...intent, id: "child", idempotency_key: "child", model_effort: "" })
      : forkApi.cancelTransferSource({ ...source, backend: phase === "cloud stop" ? "cloud_hermes" : "codex" });
    await expect.soft(action).rejects.toThrow(/Retry the transfer/);
  }
  expect(wire).toHaveBeenCalledOnce();
  expect(localStorage.getItem(key)).toBe(newer);
});

it("still retries an edit-and-resend fork after same-account renewal", async () => {
  localStorage.setItem("orb.jwt", "orb-jwt-v2:u1:admin:1:100.mac");
  const wire = vi.spyOn(globalThis, "fetch").mockImplementationOnce(async () => {
    localStorage.setItem("orb.jwt", "orb-jwt-v2:u1:admin:1:200.mac");
    return new Response("mock", { status: 401 });
  }).mockResolvedValueOnce(Response.json(destination));
  await expect(forkApi.forkMission(source.id, { ...intent, idempotency_key: "edit", model_effort: "",
    replace_message_id: "message", replacement: "edited" })).resolves.toMatchObject({ id: destination.id });
  expect(wire).toHaveBeenCalledTimes(2);
});

it("accepts a lost archive response only after a fresh matching Core read", async () => {
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockRejectedValueOnce(new DOMException("timeout","TimeoutError"))
    .mockResolvedValueOnce(Response.json({ ...source, status:"acknowledged", superseded_by_mission_id:destination.id, state_revision:21, run_generation:5 }));
  await api.archiveMission(source.id,destination.id,api.transferFence(source),intent);
  expect(fetcher.mock.calls.map(c => c[1]?.method ?? "GET")).toEqual(["POST","GET"]);
});

it("accepts an exact versioned receipt without fetching another snapshot", async () => {
  const fetcher = vi.spyOn(globalThis,"fetch").mockResolvedValueOnce(Response.json({
    ok:true, mission_id:source.id, status:"acknowledged", successor_mission_id:destination.id, state_revision:21, run_generation:5
  }));
  await api.archiveMission(source.id,destination.id,api.transferFence(source),intent);
  expect(fetcher).toHaveBeenCalledOnce();
});

it("polls a pending receipt with the same fence and never repeats the stop", async () => {
  const { stop } = startedTransfer("interrupted");
  const submit = vi.spyOn(api,"archiveMission").mockRejectedValueOnce(new api.ArchivePending(1)).mockResolvedValue(undefined);
  expect(await retryTransferArchive("source")).toBe(true);
  expect(submit).toHaveBeenCalledTimes(2);
  expect(submit.mock.calls[1]).toEqual(["source", "destination", api.transferFence(source), { ...intent, poll_only:true }]);
  expect(stop).not.toHaveBeenCalled();
});

it.each([502,503,504])("keeps a different handoff unconfirmed after a %s", async status => {
  const fetcher = vi.spyOn(globalThis,"fetch")
    .mockResolvedValueOnce(Response.json({error:"unavailable"}, {status}))
    .mockResolvedValueOnce(Response.json({ ...source, status:"acknowledged", superseded_by_mission_id:"other", state_revision:21, run_generation:5 }));
  await expect(api.archiveMission(source.id,destination.id,api.transferFence(source),intent)).rejects.toMatchObject({status});
  expect(fetcher.mock.calls.map(c => c[1]?.method ?? "GET")).toEqual(["POST","GET"]);
});
