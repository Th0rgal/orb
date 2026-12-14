import { readFileSync } from "node:fs";
import { expect, it, vi } from "vitest";
import fixture from "../../shared/orb-spec/fixtures/snapshot-admission.json";
import { snapshotAdmitted } from "../src/missionSnapshot";

it.each(fixture.cases)("admits shared snapshot pair %#", ({ prev, incoming, admitted }) => {
  expect(snapshotAdmitted(prev, incoming)).toBe(admitted);
});

it("retains finite desktop fences and treats non-finite fields as unavailable", () => {
  expect(snapshotAdmitted(
    { run_generation: -Infinity, state_revision: 1.5 },
    { run_generation: 1, state_revision: 1 },
  )).toBe(false);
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
