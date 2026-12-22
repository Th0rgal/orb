import { readFileSync } from "node:fs";
import { expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/snapshot-admission.json";
import { snapshotAdmitted } from "../src/missionSnapshot";
import { projectPageRows } from "../src/missionHierarchy";

it.each(fixture.cases)("admits shared snapshot pair %#", ({ prev, incoming, admitted }) => {
  expect(snapshotAdmitted(prev, incoming)).toBe(admitted);
});

it("admits overlapping project observations before selecting open extras", () => {
  const old = { id: "a", status: "completed", run_generation: 1, state_revision: 90 };
  const current = { ...old, status: "active", run_generation: 2, state_revision: 1 };
  for (const [history, live] of [[old, current], [current, old]]) {
    expect(projectPageRows([history], [live])).toEqual({ pageRows: [current], beyond: [] });
  }
  expect(projectPageRows([], [current, { ...old, run_generation: 3 }]).beyond).toEqual([]);
});

it("treats invalid generation and revision fences as unavailable", () => {
  for (const invalid of [-1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
    expect(snapshotAdmitted({ run_generation: 2, state_revision: 1 }, { run_generation: invalid, state_revision: 2 })).toBe(true);
    expect(snapshotAdmitted({ state_revision: invalid, updated_at: "2026-01-02" }, { state_revision: 3, updated_at: "2026-01-01" })).toBe(false);
  }
  expect(snapshotAdmitted(
    { run_generation: -Infinity, state_revision: 1.5 },
    { run_generation: 1, state_revision: 1 },
  )).toBe(true);
  expect(snapshotAdmitted(
    { run_generation: 1, state_revision: 2 },
    { run_generation: NaN, state_revision: 3 },
  )).toBe(true);
});

it("refuses to decide even a clear generation change without the shared kernel", async () => {
  vi.resetModules();
  const fresh = await import("../src/missionSnapshot");
  const decide = () => fresh.snapshotAdmitted({ run_generation: 1 }, { run_generation: 2 });
  expect(decide).toThrow("not initialized");
  const { initializeKernel } = await import("../src/orbKernelAbi");
  await initializeKernel(new Uint8Array(readFileSync("src/assets/orb_kernel.wasm")));
  expect(decide()).toBe(true);
});

it("orders live status by server version without stamping local receive time", async () => {
  const {statusVersion, statusAdmission} = await import("../src/missionSnapshot");
  const current = { run_generation: 163, state_revision: 329 };
  expect(statusAdmission(current, statusVersion({run_generation:162,state_revision:999}))).toBe("ignore");
  expect(statusAdmission(current, statusVersion({state_revision:328, at:"2099-01-01"}))).toBe("ignore");
  expect(statusAdmission(current, current)).toBe("ignore");
  expect(statusAdmission(current, statusVersion({state_revision:330}))).toBe("apply");
  expect(statusAdmission(current, statusVersion({run_generation:164,state_revision:1}))).toBe("apply");
  expect(statusAdmission(current, statusVersion({state_revision:-1}))).toBe("refresh");
  expect(statusAdmission(current, statusVersion({}))).toBe("refresh");
});
