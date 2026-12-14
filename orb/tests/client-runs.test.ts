import { afterEach, expect, it, vi } from "vitest";
import { beginClientRun } from "../src/clientRuns";
afterEach(() => { vi.restoreAllMocks(); delete (window as any).__TAURI_INTERNALS__; });
it("does not bypass execution permits after a transient failure", async () => {
  (window as any).__TAURI_INTERNALS__ = { invoke: vi.fn().mockResolvedValue("11111111-1111-1111-1111-111111111111") };
  const fetch = vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("network unavailable"));
  await expect(beginClientRun("new", "hello", "/workspace")).rejects.toThrow("network unavailable");
  expect(fetch).toHaveBeenCalledOnce();
});
it("retains old local launches only when the backend lacks transfer capability", async () => {
  (window as any).__TAURI_INTERNALS__ = { invoke: vi.fn().mockResolvedValue("11111111-1111-1111-1111-111111111111") };
  vi.spyOn(globalThis, "fetch").mockImplementation(async url => String(url).includes("/legacy?include_history=false")
    ? new Response('{"id":"legacy"}') : new Response("Not found", { status: 404 }));
  const result = await beginClientRun("legacy", "hello", "/workspace");
  expect(result.receipt.legacy).toBe(true); expect(result.receipt.prompt).toBe("hello");
});
it("cannot downgrade permit support when the mission itself is missing", async () => {
  (window as any).__TAURI_INTERNALS__ = { invoke: vi.fn().mockResolvedValue("11111111-1111-1111-1111-111111111111") };
  const fetch = vi.spyOn(globalThis, "fetch").mockImplementation(async () => new Response("Not found", { status: 404 }));
  await expect(beginClientRun("deleted", "hello", "/workspace")).rejects.toThrow();
  expect(fetch.mock.calls.some(([url]) => String(url).includes("/deleted?include_history=false"))).toBe(true);
});
it("requires updating an old native client when the backend has transfer fences", async () => {
  (window as any).__TAURI_INTERNALS__ = { invoke: vi.fn().mockRejectedValue(new Error("unknown command")) };
  vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response(JSON.stringify({ version: 1 })));
  await expect(beginClientRun("updated", "hello", "/workspace")).rejects.toThrow("Update Orb desktop");
});

it("reports native permission failures without pretending the desktop is outdated", async () => {
  (window as any).__TAURI_INTERNALS__ = { invoke: vi.fn().mockRejectedValue("local_machine_identity not allowed") };
  const fetch = vi.spyOn(globalThis, "fetch");
  await expect(beginClientRun("blocked", "hello", "/workspace")).rejects.toThrow("Could not identify this computer: local_machine_identity not allowed");
  expect(fetch).not.toHaveBeenCalled();
});

it("never borrows a replacement permit for a receiptless completion or scheduled wakeup", async () => {
  const { setClientMissionStatus } = await import("../src/api");
  const { rememberClientRunReceipt } = await import("../src/clientRuns");
  rememberClientRunReceipt("replacement", {run_id:"11111111-1111-4111-8111-111111111111", generation:3});
  const fetch = vi.spyOn(globalThis, "fetch");
  await setClientMissionStatus("replacement", "failed");
  await setClientMissionStatus("missing", "interrupted", undefined, "scheduled");
  await setClientMissionStatus("legacy", "interrupted", {run_id:"old",generation:0,legacy:true});
  expect(fetch).not.toHaveBeenCalled();
});

it("settles only the scheduled launch pair without copying native response fields", async () => {
  const { setClientMissionStatus } = await import("../src/api");
  const fetch = vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response('{"ok":true}'));
  const receipt = {run_id:"11111111-1111-4111-8111-111111111111",generation:Number.MAX_SAFE_INTEGER,status:"failed",delivered_prompt:"private"};
  await setClientMissionStatus("scheduled", "awaiting_user", receipt, "wake-1");
  expect(fetch).toHaveBeenCalledOnce();
  expect(JSON.parse(String(fetch.mock.calls[0][1]?.body))).toEqual({
    status:"awaiting_user",scheduled_execution_id:"wake-1",run_id:receipt.run_id,generation:receipt.generation,
  });
});

it.each([0,-1,1.5,2**53,NaN])("rejects inexact or invalid generation %s before settlement", async generation => {
  const { setClientMissionStatus } = await import("../src/api");
  const fetch = vi.spyOn(globalThis, "fetch");
  await expect(setClientMissionStatus("scheduled", "failed", {run_id:"run",generation})).rejects.toThrow("Invalid local launch receipt");
  expect(fetch).not.toHaveBeenCalled();
});

it.each(["9007199254740993", "9223372036854775807"])("round-trips an exact signed 64-bit generation %s", async exact => {
  const { setClientMissionStatus, appendClientTranscript } = await import("../src/api");
  const fetch = vi.spyOn(globalThis, "fetch").mockImplementation(async () => new Response('{"ok":true}'));
  const receipt = {run_id:"11111111-1111-4111-8111-111111111111", generation:Number(exact), generation_decimal:exact};
  await appendClientTranscript("precise", "assistant", "result", "ev", receipt);
  await setClientMissionStatus("precise", "awaiting_user", receipt, "scheduled");
  expect(fetch).toHaveBeenCalledTimes(2);
  for (const [,init] of fetch.mock.calls) expect(String(init?.body)).toContain('"generation":' + exact + '}');
});

it.each(["1", "02", "2e0", "2.0", "2\n", "9223372036854775808", '2,"status":"failed"'])("refuses a malformed or mixed decimal %s", async exact => {
  const { setClientMissionStatus } = await import("../src/api");
  const fetch = vi.spyOn(globalThis, "fetch");
  const receipt = {run_id:"11111111-1111-4111-8111-111111111111", generation:exact.length === 19 ? Number(exact) : 2, generation_decimal:exact};
  await expect(setClientMissionStatus("precise", "awaiting_user", receipt)).rejects.toThrow("Invalid local launch receipt");
  expect(fetch).not.toHaveBeenCalled();
});
