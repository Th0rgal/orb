import { beforeEach, expect, it, vi } from "vitest";
import type { Mission } from "../src/api";
import type { LocalBinding } from "../src/localAgents";

const calls = vi.hoisted(() => ({
  get: vi.fn(), fork: vi.fn(), insert: vi.fn(), binding: vi.fn(), cli: vi.fn(),
  refresh: vi.fn(), version: vi.fn(), device: vi.fn(), native: vi.fn(),
}));
vi.mock("../src/forkApi", () => ({ forkMission: calls.fork }));
vi.mock("../src/api", () => ({ getMission: calls.get, connectionVersion: calls.version }));
vi.mock("../src/clientRuns", () => ({ machineIdentity: calls.device, nativeInvoke: calls.native }));
vi.mock("../src/localAgents", () => ({
  localAgentForLaunch: calls.cli, localBinding: calls.binding,
  insertForkBinding: calls.insert, refreshLocalBindings: calls.refresh,
}));
vi.mock("../src/log", () => ({ log: { warn: vi.fn() } }));
import { forkWithLocalBinding, reconnectLocalFork } from "../src/localFork";

const parentId = "bed44c10-b895-4fa2-bbce-b83a16a790a2";
const childId = "b9ac900c-8743-43ae-8fa9-43f3ad7feeee";
const parent = { id: parentId, placement_kind: "client", owner_username: "alice", viewer_role: "owner",
  backend: "codex", project: "p", working_directory: "/reported", tags: ["client-device:laptop"] } as Mission;
const child = { ...parent, id: childId, parent_mission_id: parentId, model_override: "chosen",
  tags: [...parent.tags!, ...["forked-from:", "fork-of:", "fork-workspace:"].map(t => t + parentId)] };
const binding: LocalBinding = { harness: "codex", cwd: "/local", bin: "/bin/codex", accountSource: "core",
  permissionMode: "bypassPermissions", planMode: true, sessionId: "parent-session", transferId: "old-transfer" };

beforeEach(() => {
  vi.resetAllMocks();
  calls.native.mockReturnValue(true);
  calls.device.mockResolvedValue("laptop");
  calls.version.mockReturnValue(1);
  calls.binding.mockImplementation(id => id === parentId ? binding : undefined);
  calls.get.mockImplementation(async id => id === parentId ? parent : child);
});

it("reconnects through fresh owner reads using local paths and the child's model", async () => {
  await reconnectLocalFork(child);
  expect(calls.get.mock.calls).toEqual([childId, parentId].map(id =>
    [id, { coreOnly: true, fresh: true, includeHistory: false }]));
  expect(calls.insert).toHaveBeenCalledWith(childId, expect.objectContaining({
    harness: "codex", bin: "/bin/codex", cwd: "/local", model: "chosen", accountSource: "core",
  }));
  expect(calls.insert.mock.calls[0][1]).not.toHaveProperty("sessionId");
  expect(calls.insert.mock.calls[0][1]).not.toHaveProperty("transferId");
});

it.each([
  { viewer_role: "participant" }, { owner_username: "bob" }, { project: "other" },
  { placement_kind: "remote" }, { working_directory: "/different" },
  { parent_mission_id: childId }, { tags: ["client-device:laptop", "fork-of:" + parentId] },
  { tags: [...child.tags, "client-device:other"] }, { tags: [...child.tags, "fork-workspace:other"] },
])("rejects unverified child metadata %o", async changes => {
  calls.get.mockImplementation(async id => id === childId ? { ...child, ...changes } : parent);
  await reconnectLocalFork(child);
  expect(calls.insert).not.toHaveBeenCalled();
});

it("preserves an existing child binding and refuses a changed connection", async () => {
  calls.binding.mockReturnValue(binding);
  await reconnectLocalFork(child);
  expect(calls.get).not.toHaveBeenCalled();
  calls.binding.mockImplementation(id => id === parentId ? binding : undefined);
  calls.version.mockReturnValueOnce(1).mockReturnValue(2);
  await reconnectLocalFork(child);
  expect(calls.insert).not.toHaveBeenCalled();
});

it("uses the scanned executable for the destination harness on creation", async () => {
  calls.fork.mockResolvedValue({ id: childId });
  calls.get.mockImplementation(async id => id === childId ? { ...child, backend: "pi" } : parent);
  calls.cli.mockResolvedValue({ installed: true, path: "/local/pi" });
  await forkWithLocalBinding(parent, { backend: "pi", model_override: "", model_effort: "", idempotency_key: "transfer" });
  expect(calls.insert).toHaveBeenCalledWith(childId, expect.objectContaining({ bin: "/local/pi", harness: "pi" }));
  const transferred = calls.insert.mock.calls[0][1];
  expect(transferred).not.toHaveProperty("accountSource");
  expect(transferred).not.toHaveProperty("permissionMode");
  expect(transferred).not.toHaveProperty("planMode");
});

it("recovers a summary on open and rejects ambiguous workspace provenance on the parent", async () => {
  const hint = { ...child, tags: undefined, parent_mission_id: undefined };
  await reconnectLocalFork(hint);
  expect(calls.insert).toHaveBeenCalledTimes(1);
  calls.insert.mockClear();
  calls.get.mockImplementation(async id => id === parentId ? {
    ...parent, tags: [...parent.tags!, "fork-workspace:", "fork-workspace:unrelated"],
  } : child);
  await reconnectLocalFork(hint);
  expect(calls.insert).not.toHaveBeenCalled();
});

it("accepts refreshed binding objects, but preserves an intervening child binding", async () => {
  calls.binding.mockImplementation(id => id === parentId ? { ...binding } : undefined);
  await reconnectLocalFork(child);
  expect(calls.insert).toHaveBeenCalledTimes(1);
  calls.insert.mockClear();
  let childBinding: LocalBinding | undefined;
  calls.get.mockImplementation(async id => id === parentId ? parent : { ...child, backend: "claudecode" });
  calls.binding.mockImplementation(id => id === parentId ? binding : childBinding);
  calls.cli.mockImplementation(async () => {
    childBinding = binding;
    return { installed: true, path: "/local/claude" };
  });
  await reconnectLocalFork(child);
  expect(calls.insert).not.toHaveBeenCalled();
});

it.each([
  ["claudecode", "claudecode", true, true],
  ["codex", "codex", false, true],
  ["claudecode", "codex", false, false],
])("scopes permissions and accounts on %s to %s", async (from, to, permissions, accounts) => {
  const src = { ...binding, harness: from };
  calls.get.mockImplementation(async id => id === parentId ? { ...parent, backend: from } : { ...child, backend: to });
  calls.binding.mockImplementation(id => id === parentId ? src : undefined);
  calls.cli.mockResolvedValue({ installed: true, path: "/local/target" });
  await reconnectLocalFork(child);
  const target = calls.insert.mock.calls[0][1];
  expect(target.permissionMode).toBe(permissions ? "bypassPermissions" : undefined);
  expect(target.accountSource).toBe(accounts ? "core" : undefined);
  expect(target.planMode).toBe(accounts ? true : undefined);
});

it("refuses an unavailable local transfer harness before committing a fork", async () => {
  calls.cli.mockResolvedValue({ installed: false });
  await expect(forkWithLocalBinding(parent, { backend: "pi", model_override: "", model_effort: "", idempotency_key: "transfer" }))
    .rejects.toThrow("pi is not installed");
  expect(calls.fork).not.toHaveBeenCalled();
});
