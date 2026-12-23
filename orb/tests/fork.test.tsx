import { createSignal } from "solid-js";
import * as transfer from "../src/forkTransfer";
import * as forkApi from "../src/forkApi";
import * as localAgents from "../src/localAgents";
import * as clientLink from "../src/clientLink";
import fixtures from "../../shared/orb-spec/fixtures/fork-context.json";
import { render, fireEvent, waitFor, screen, cleanup } from "@solidjs/testing-library";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { ForkMission, destinationStartupOutcome, observeTransferDestination, resetTransfersForTest, stopSource, transferForSource } from "../src/ForkMission";
import { forkContext } from "../src/forkContext";
import { clearToasts } from "../src/toast";
import * as api from "../src/api";

const mission = { id: "source", state_revision: 20, run_generation: 4, title: "Original", backend: "grok", model_override: "grok-4.6", status: "active", history: [], created_at: "", updated_at: "" };
const choices = [
  { backend: { id: "grok", name: "Grok Build" }, models: [{ value: "grok-4.6", label: "Grok 4.6" }] },
  { backend: { id: "codex", name: "Codex" }, models: [{ value: "gpt-6-astra", label: "GPT-6 Astra" }] },
  { backend: { id: "opencode", name: "OpenCode" }, models: [{ value: "builtin/smart", label: "Smart (Default)" }] },
] as api.HarnessChoice[];

// jsdom lacks IndexedDB. Browser tests exercise real cross-window locking.
beforeEach(() => {
  vi.spyOn(transfer, "withTransferLock").mockImplementation(run => run());
});

afterEach(() => {
  cleanup();
  resetTransfersForTest();
  localStorage.clear();
  clearToasts();
  vi.restoreAllMocks();
});

it("stops the source before transferring and archives only after destination startup is confirmed", async () => {
  const calls: string[] = [];
  let stopped = false;
  const forked: api.Mission = { ...mission, id: "fork", backend: "codex", model_override: "gpt-6-astra", status: "active", tags: ["fork-of:source"] };
  vi.spyOn(api, "getMission").mockImplementation(async (id: string) =>
    id === "fork" ? forked : ({ ...mission, status: stopped ? "interrupted" : "active", state_revision: stopped ? 22 : 20, run_generation: stopped ? 5 : 4 }),
  );
  vi.spyOn(forkApi, "cancelTransferSource").mockImplementation(async () => { calls.push("stop"); stopped = true; return { expected_state_revision: 22, expected_run_generation: 5 }; });
  const fork = vi.spyOn(forkApi, "forkMission").mockImplementation(async () => { calls.push("fork"); return forked; });
  const archive = vi.spyOn(api, "archiveMission").mockImplementation(async () => { calls.push("archive"); });
  const opened = vi.fn();
  render(() => <ForkMission mission={mission} choices={choices} destination="DGX Spark" onClose={() => {}} onFork={opened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Codex" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /GPT-6 Astra/ }));
  expect(fork).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("menuitem", { name: "Default (Medium)" }));
  await waitFor(() => expect(opened).toHaveBeenCalledWith(expect.objectContaining({ id: "fork" })));
  // Premature archiving is forbidden while the destination has not produced output yet.
  expect(calls).toEqual(["stop", "fork"]);
  expect(transferForSource("source")?.stage).toBe("destination_starting");

  // Confirm startup via first output (and replay to prove archiving is idempotent).
  observeTransferDestination(forked, [
    { kind: "user", key: "u", text: "Carried prompt" },
    { kind: "think", key: "t", text: "Inspecting workspace", done: false },
  ]);
  observeTransferDestination(forked, [
    { kind: "user", key: "u", text: "Carried prompt" },
    { kind: "text", key: "a", text: "Ready.", live: false },
  ]);
  await waitFor(() => expect(archive).toHaveBeenCalledOnce());
  expect(calls).toEqual(["stop", "fork", "archive"]);
  expect(transferForSource("source")).toMatchObject({ stage: "running", archiveState: "archived" });
});

it("retains the source unarchived and preserves the receipt when destination launch fails immediately", async () => {
  vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  const forked: api.Mission = { ...mission, id: "d65744b9", backend: "opencode", model_override: "builtin/smart", status: "active", tags: ["fork-of:source"] };
  const fork = vi.spyOn(forkApi, "forkMission").mockResolvedValue(forked);
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  const opened = vi.fn();

  const first = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "OpenCode" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Smart \(Default\)/ }));
  await waitFor(() => expect(opened).toHaveBeenCalledWith(expect.objectContaining({ id: "d65744b9" })));
  first.unmount();

  observeTransferDestination(
    { ...forked, status: "failed", status_message: "Model error" },
    [
      { kind: "user", key: "u", text: "Carried prompt" },
      { kind: "error", key: "e", text: "/srv/sandboxed-storage/workspaces/mission-86d91cc3/.sandboxed-sh-opencode-cmd.sh: 2: opencode: Argument list too long", terminal: true },
    ],
  );
  expect(transferForSource("source")?.stage).toBe("failed");
  expect(archive).not.toHaveBeenCalled();

  // Re-selecting the identical broken target reuses the existing receipt without spawning a second writer.
  const reopened = vi.fn();
  const second = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={reopened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "OpenCode" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Smart \(Default\)/ }));
  await waitFor(() => expect(reopened).toHaveBeenCalledWith(expect.objectContaining({ id: "d65744b9" })));
  expect(fork).toHaveBeenCalledOnce();
  expect(archive).not.toHaveBeenCalled();
  second.unmount();
});

it("retries an archive failure after startup without launching or stopping another agent", async () => {
  const forked: api.Mission = { ...mission, id: "fork", status: "awaiting_user" };
  vi.spyOn(api, "getMission").mockImplementation(async (id: string) =>
    id === "fork" ? forked : ({ ...mission, status: "failed" }),
  );
  const stop = vi.spyOn(forkApi, "cancelTransferSource");
  const fork = vi.spyOn(forkApi, "forkMission").mockResolvedValue(forked);
  const archive = vi.spyOn(api, "archiveMission").mockRejectedValueOnce(new Error("Archive offline")).mockResolvedValue(undefined);
  const opened = vi.fn();
  const first = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await waitFor(() => expect(archive).toHaveBeenCalledOnce());
  await waitFor(() => expect(transferForSource("source")?.archiveState).toBe("failed"));
  first.unmount();

  const secondOpened = vi.fn();
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={secondOpened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Retry archiving" }));
  await waitFor(() => expect(archive).toHaveBeenCalledTimes(2));
  await waitFor(() => expect(secondOpened).toHaveBeenCalledWith(expect.objectContaining({ id: "fork" })));
  expect(fork).toHaveBeenCalledOnce();
  expect(stop).not.toHaveBeenCalled();
});

it("keeps the exact request identity after an uncertain launch response", async () => {
  vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "failed" });
  vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  const fork = vi.spyOn(forkApi, "forkMission").mockRejectedValueOnce(new Error("Response lost")).mockResolvedValue({ ...mission, id: "fork", status: "awaiting_user" });
  const opened = vi.fn();
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await waitFor(() => expect(screen.getByRole("menuitem", { name: "Retry transfer" })).toBeTruthy());
  expect(transferForSource("source")?.stage).toBe("source_stopped");
  fireEvent.click(screen.getByRole("menuitem", { name: "Retry transfer" }));
  await waitFor(() => expect(opened).toHaveBeenCalledOnce());
  expect(fork.mock.calls[1]).toEqual(fork.mock.calls[0]);
  expect(fork.mock.calls[0][1].id).toBe(fork.mock.calls[0][1].idempotency_key);
});

it("refuses to proceed when stop times out, including a live remote job on a failed mission", async () => {
  vi.useFakeTimers();
  try {
    vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "failed", remote_job: { node_state: "running" } } as api.Mission);
    vi.spyOn(forkApi, "cancelTransferSource").mockResolvedValue({ expected_state_revision: 22, expected_run_generation: 5 });
    const result = expect(stopSource("source")).rejects.toThrow("has not stopped");
    await vi.runAllTimersAsync();
    await result;
  } finally { vi.useRealTimers(); }
});

it("keeps the transfer open while shutdown is in flight", async () => {
  let finish!: (mission: api.Mission) => void;
  vi.spyOn(api, "getMission").mockImplementation(() => new Promise(resolve => { finish = resolve; }));
  const fork = vi.spyOn(forkApi, "forkMission").mockRejectedValue(new Error("Offline"));
  const closed = vi.fn();
  const ui = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={closed} onFork={() => {}} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  expect(transferForSource("source")?.stage).toBe("preparing");
  expect(screen.getByRole("status").textContent).toContain("Transferring…");
  fireEvent.keyDown(screen.getByRole("menu", { name: "Transfer to another agent" }), { key: "Tab" });
  fireEvent.keyDown(screen.getByRole("menu", { name: "Transfer to another agent" }), { key: "ArrowLeft" });
  expect(closed).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
  finish({ ...mission, status: "failed" });
  await waitFor(() => expect(fork).toHaveBeenCalledOnce());
  ui.unmount();
});

it("reports an old backend without falling back to destructive model switching", async () => {
  vi.spyOn(globalThis, "fetch").mockResolvedValue(new Response("", { status: 404 }));
  await expect(forkApi.forkMission("source", { backend: "codex", model_override: "gpt-6-astra", model_effort: "", idempotency_key: "key" })).rejects.toThrow("backend needs the conversation-fork update");
});

it("only folds complete structured history and preserves literal message content", () => {
  const value = { source_mission_id: "source", source_title: "Original", messages: [{ role: "user", content: "<fork_context>literal</fork_context>" }] };
  const text = `Continue the work from this conversation in a fresh native session.\n<fork_context>\n${JSON.stringify(value)}\n</fork_context>`;
  expect(forkContext(text)).toEqual(value);
  expect(forkContext(text.slice(0, -1))).toBeNull();
  expect(forkContext("normal prompt")).toBeNull();
});

it("splits an edited message from the history it was sent after", () => {
  const value = { source_mission_id: "source", source_title: null, messages: [{ role: "assistant", content: "a\n</fork_context>" }] };
  const text = `The user edited a message in this conversation and sent it again.\n\n<fork_context>\n${JSON.stringify(value)}\n</fork_context>\n\nCurrent request:\nNew text\n</fork_context>`;
  expect(forkContext(text)).toEqual({ ...value, request: "New text\n</fork_context>" });
  expect(forkContext(text.replace("Current request:", "Other:"))).toBeNull();
});

it("dismisses a positioned sidebar fork when clicking outside its portal", () => {
  const closed = vi.fn();
  const ui = render(() => <ForkMission mission={mission} choices={choices} destination="Core" anchor={document.createElement("button")} onClose={closed} onFork={() => {}} />);
  fireEvent.pointerDown(screen.getByRole("menuitem", { name: "Codex" }));
  expect(closed).not.toHaveBeenCalled();
  fireEvent.pointerDown(document.body);
  expect(closed).toHaveBeenCalledOnce();
  ui.unmount();
});

it("hands off a completed Paloma cloud conversation into a chosen workspace machine", async () => {
  const cloudSource: api.Mission = {
    id: "cloud-source", state_revision: 20, run_generation: 4,
    title: "Memory recall",
    backend: "cloud_hermes",
    status: "completed",
    history: [],
    created_at: "",
    updated_at: "",
  };
  const handedOff: api.Mission = {
    ...cloudSource,
    id: "ws-child",
    backend: "codex",
    model_override: "gpt-6-astra",
    remote_node_id: "babylon",
    status: "active",
    tags: ["fork-of:cloud-source"],
  };
  vi.spyOn(api, "getMission").mockResolvedValue(cloudSource);
  const stop = vi.spyOn(forkApi, "cancelTransferSource");
  const fork = vi.spyOn(forkApi, "forkMission").mockResolvedValue(handedOff);
  const opened = vi.fn();
  const ui = render(() => (
    <ForkMission
      mission={cloudSource}
      choices={choices}
      destination="Paloma"
      targets={[
        { id: "core", label: "Core", remoteNodeId: null },
        { id: "babylon", label: "babylon", remoteNodeId: "babylon" },
      ]}
      onClose={() => {}}
      onFork={opened}
    />
  ));
  expect(screen.getByRole("menu", { name: "Continue in workspace" })).toBeTruthy();
  fireEvent.click(screen.getByRole("menuitemradio", { name: "babylon" }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Codex" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /GPT-6 Astra/ }));
  fireEvent.click(screen.getByRole("menuitem", { name: "Default (Medium)" }));
  await waitFor(() => expect(opened).toHaveBeenCalledWith(expect.objectContaining({ id: "ws-child" })));
  expect(stop).not.toHaveBeenCalled();
  expect(fork).toHaveBeenCalledWith(
    "cloud-source",
    expect.objectContaining({
      backend: "codex",
      model_override: "gpt-6-astra",
      remote_node_id: "babylon",
    }),
  );
  ui.unmount();
});

for (const fixture of fixtures) it(`fork context fixture: ${fixture.name}`, () => {
  const parsed = forkContext(fixture.text);
  if (!fixture.valid) expect(parsed).toBeNull();
  else {
    expect(parsed?.messages).toEqual(fixture.messages);
    expect(parsed?.request ?? null).toEqual(fixture.request);
  }
});

it("never guesses a revision after stopping the original", async () => {
  let stopped = false;
  vi.spyOn(api,"getMission").mockImplementation(async () => stopped
    ? { ...mission, status:"interrupted", state_revision:undefined }
    : mission);
  vi.spyOn(forkApi, "cancelTransferSource").mockImplementation(async () => { stopped = true; return { expected_state_revision: 22, expected_run_generation: 5 }; });
  const fork = vi.spyOn(forkApi, "forkMission");
  const opened = vi.fn();
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await waitFor(() => expect(screen.getAllByText(/exact mission version/).length).toBeGreaterThan(0));
  expect(stopped).toBe(true);
  expect(fork).not.toHaveBeenCalled();
  expect(opened).not.toHaveBeenCalled();
});

it("locks the picker after a restart during preview and resumes the saved destination only on explicit retry", async () => {
  const snapshot = { ...mission, status:"interrupted" };
  const child = { ...mission, id:"fork", status:"pending", parent_mission_id:"source", tags:["fork-of:source"] };
  const get = vi.spyOn(api,"getMission").mockImplementation(async id => id === mission.id ? snapshot : child);
  const fork = vi.spyOn(forkApi, "forkMission").mockImplementation(async (_id, payload) => {
    child.id = payload.id!;
    return child;
  });
  const archive = vi.spyOn(api,"archiveMission").mockResolvedValue(undefined);
  const opened = vi.fn();
  const ui = () => render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  const first = ui();
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await waitFor(() => expect(opened).toHaveBeenCalledOnce());
  first.unmount();
  resetTransfersForTest();
  get.mockClear();
  ui();
  expect((screen.getByRole("menuitem", {name:"Codex"}) as HTMLButtonElement).disabled).toBe(true);
  expect(get).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("menuitem", {name:"Retry transfer"}));
  await waitFor(() => expect(opened).toHaveBeenCalledTimes(2));
  expect(opened).toHaveBeenLastCalledWith(child);
  expect(get.mock.calls[0][0]).toBe(child.id);
  expect(fork).toHaveBeenCalledOnce();
  expect(archive).not.toHaveBeenCalled();
});

it.each([
  {ok:true, mission_id:"other", state_revision:22,run_generation:5},
  {ok:true, mission_id:"source", state_revision:20,run_generation:5},
  {ok:true, mission_id:"source", state_revision:22,run_generation:6},
  {ok:true, mission_id:"source", run_generation:5},
])("rejects a mismatched stop receipt %o without polling a later run", async receipt => {
  const fetcher = vi.spyOn(globalThis,"fetch").mockResolvedValue(Response.json(receipt));
  const read = vi.spyOn(api,"getMission");
  await expect(stopSource(mission.id,mission)).rejects.toThrow("did not confirm");
  expect(read).not.toHaveBeenCalled();
  expect(fetcher).toHaveBeenCalledOnce();
  expect(JSON.parse(String(fetcher.mock.calls[0][1]?.body))).toEqual(api.transferFence(mission));
});

it.each([4,5])("never writes unversioned local status after the process stops (generation %i)", async generation => {
  vi.spyOn(localAgents,"localBinding").mockReturnValue({ harness:"codex", bin:"codex", cwd:"/tmp" });
  vi.spyOn(localAgents,"stopLocal").mockResolvedValue();
  vi.spyOn(clientLink,"flushClientLink").mockResolvedValue(false);
  vi.spyOn(api,"getMission").mockResolvedValueOnce({...mission,run_generation:generation})
    .mockResolvedValue({...mission,status:"interrupted",state_revision:22,run_generation:5});
  const fetcher = vi.spyOn(globalThis,"fetch").mockResolvedValue(Response.json({
    ok:true, mission_id:mission.id, state_revision:22, run_generation:5,
  }));
  const result = stopSource(mission.id,mission);
  if (generation === 5) {
    await expect(result).rejects.toThrow("local agent changed");
    expect(fetcher).not.toHaveBeenCalled();
  } else {
    await expect(result).resolves.toMatchObject({state_revision:22,run_generation:5});
    expect(fetcher).toHaveBeenCalledOnce();
    expect(String(fetcher.mock.calls[0][0])).toContain("/missions/source/transfer-stop");
  }
});

it("releases a reviewed stale archive after reload and gives the next transfer a fresh identity", async () => {
  const snapshot = { ...mission, status: "interrupted" };
  const read = vi.spyOn(api, "getMission").mockImplementation(async () => ({ ...snapshot }));
  const fork = vi.spyOn(forkApi, "forkMission").mockImplementation(async (_, body) =>
    ({ ...mission, id: body.id!, status: "awaiting_user" }));
  const stop = vi.spyOn(forkApi, "cancelTransferSource");
  const archive = vi.spyOn(api, "archiveMission").mockImplementationOnce(async () => {
    snapshot.state_revision++;
    snapshot.run_generation++;
    throw new api.ApiError(409, '{"error":"transfer_source_changed"}');
  }).mockResolvedValue(undefined);
  const ui = () => render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  const choose = () => {
    fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
    fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  };
  const first = ui();
  choose();
  await waitFor(() => expect(transferForSource("source")?.archiveState).toBe("failed"));
  first.unmount();
  resetTransfersForTest();
  snapshot.status = "active";
  ui();
  expect(screen.queryByText("Dismiss this transfer")).toBeNull();
  fireEvent.click(screen.getByRole("menuitem", { name: "Retry archiving" }));
  const dismiss = await screen.findByText("Dismiss this transfer");
  expect((screen.getByText("Grok Build").closest("button") as HTMLButtonElement).disabled).toBe(true);
  read.mockRejectedValueOnce(new Error("Cannot verify source"));
  fireEvent.click(dismiss);
  await screen.findByText(/Cannot verify source/);
  expect(transferForSource("source")?.archiveState).toBe("failed");
  fireEvent.click(screen.getByText("Dismiss this transfer"));
  await waitFor(() => expect(transferForSource("source")).toBeUndefined());
  expect(stop).not.toHaveBeenCalled();
  expect(archive).toHaveBeenCalledOnce();
  expect(fork).toHaveBeenCalledOnce();
  snapshot.status = "interrupted";
  choose();
  await waitFor(() => expect(archive).toHaveBeenCalledTimes(2));
  expect(archive.mock.calls[1][2]).toEqual(api.transferFence(snapshot));
  expect(fork.mock.calls[1][1].id).not.toBe(fork.mock.calls[0][1].id);
});

it.each([
  { status: "failed" },
  { status: "active", remote_job: { node_state: "failed", exit_code: 1 } },
  { status: "awaiting_user", remote_job: { phase: "finished", exit_code: 1 } },
])("rejects copied output when destination startup failed %o", async failure => {
  const child = { ...mission, id: "fork", status: "active" };
  vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  vi.spyOn(forkApi, "forkMission").mockResolvedValue(child);
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  fireEvent.click(screen.getByText("Grok Build"));
  fireEvent.click(screen.getByText("Grok 4.6"));
  await waitFor(() => expect(transferForSource("source")?.stage).toBe("destination_starting"));
  observeTransferDestination({ ...child, ...failure } as api.Mission, [
    { kind:"user", key:"u", text:"old" }, { kind:"text", key:"a", text:"Copied", live:false },
  ], true);
  expect(transferForSource("source")?.stage).toBe("failed");
  expect(archive).not.toHaveBeenCalled();
});

it.each([19, 21])("fences local interruption on the actual post-flush revision %i", async revision => {
  vi.spyOn(localAgents,"localBinding").mockReturnValue({ harness:"codex", bin:"codex", cwd:"/tmp" });
  vi.spyOn(localAgents,"stopLocal").mockResolvedValue();
  vi.spyOn(clientLink,"flushClientLink").mockResolvedValue(true);
  const fresh = {...mission,state_revision:revision};
  const settled = {...mission,status:"interrupted",state_revision:22,run_generation:5};
  vi.spyOn(api,"getMission").mockResolvedValueOnce(fresh).mockResolvedValue(settled);
  const stop = vi.spyOn(forkApi,"cancelTransferSource").mockResolvedValue(api.transferFence(settled));
  const result = stopSource(mission.id,mission);
  if (revision < mission.state_revision) {
    await expect(result).rejects.toThrow("local agent changed");
    expect(stop).not.toHaveBeenCalled();
  } else {
    await expect(result).resolves.toEqual(settled);
    expect(stop.mock.calls).toEqual([[fresh]]);
  }
});

const restoredChild = { ...mission, id:"child", parent_mission_id:"source", tags:["fork-of:source"],
  status:"awaiting_user", model_effort:"high", superseded_by_mission_id:"" };
async function resumeFixture(started: boolean, child: api.Mission | null = restoredChild, source = {...mission,status:"interrupted"}, known = true, shown: api.Mission = mission) {
  const { transferScope } = await import("../src/forkTransfer");
  localStorage.setItem(transferScope(mission.id), JSON.stringify({
    // Older writers did not necessarily serialize the fields in our order.
    sourceId: mission.id, targetSignature:"sig", fence:api.transferFence(mission), started,
    destinationId: known ? "child" : undefined,
    payload:{id:"child",idempotency_key:"child",backend:"grok",model_override:"grok-4.6",model_effort:"high"},
  }));
  vi.spyOn(api,"getMission").mockImplementation(async id => {
    if (id !== mission.id && !child) throw new api.ApiError(404, "{}");
    return id === mission.id ? source : child!;
  });
  const archive=vi.spyOn(api,"archiveMission").mockResolvedValue(undefined);
  const fork=vi.spyOn(forkApi,"forkMission").mockResolvedValue(restoredChild);
  const stop=vi.spyOn(forkApi,"cancelTransferSource");
  const opened=vi.fn(), close=vi.fn();
  render(() => <ForkMission mission={shown} choices={choices} destination="Core" onClose={close} onFork={opened} />);
  return {archive,fork,stop,opened,close};
}

// Mission cb59518a: the fork reply was lost, then the original ran 39 more turns.
it.each([[true, true], [false, true], [true, false]])("unlocks the menu when the original outlived an unfinished transfer (fork created %s, view current %s)", async (created, current) => {
  const moved = { ...mission, status: "completed", state_revision: 99, run_generation: 43 };
  const child = created ? { ...restoredChild, state_revision: 57, run_generation: 28 } : null;
  const { opened, fork, stop, archive } = await resumeFixture(false, child, moved, false, current ? moved : mission);
  // A view from before those turns learns it from Retry.
  if (!current) fireEvent.click(screen.getByText("Retry transfer"));
  await waitFor(() => expect((screen.getByRole("menuitem", { name: "Grok Build" }) as HTMLButtonElement).disabled).toBe(false));
  expect(transferForSource("source")).toBeUndefined();
  expect(Object.keys(localStorage).filter(key => key.startsWith("orb.handoff"))).toEqual([]);
  expect(screen.queryByText("Retry transfer")).toBeNull();
  if (created) {
    fireEvent.click(screen.getByText("Open it (Grok Build)"));
    expect(opened).toHaveBeenCalledWith(expect.objectContaining({ id: "child" }));
  } else expect(screen.queryByText(/Open it/)).toBeNull();
  for (const write of [fork, stop, archive]) expect(write).not.toHaveBeenCalled();
});

it("keeps an unfinished transfer while the original has not run again or cannot be read", async () => {
  await resumeFixture(false, restoredChild, { ...mission, status: "interrupted", state_revision: 21 }, false);
  await new Promise(resolve => setTimeout(resolve, 20));
  expect(transferForSource("source")).toBeTruthy();
  expect(api.getMission).not.toHaveBeenCalled();
  cleanup(); resetTransfersForTest();
  vi.mocked(api.getMission).mockRejectedValue(new Error("offline"));
  render(() => <ForkMission mission={{ ...mission, run_generation: 43 }} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  await new Promise(resolve => setTimeout(resolve, 20));
  expect(transferForSource("source")).toBeTruthy();
  expect(screen.getByText("Retry transfer")).toBeTruthy();
});

it.each([false,true])("reopens a saved archive destination after reload (conflict %s)", async conflict => {
  const {archive,opened,close,fork,stop}=await resumeFixture(true);
  if (conflict) archive.mockRejectedValueOnce(new api.ApiError(409,'{"error":"successor_changed"}'));
  fireEvent.click(screen.getByText("Retry archiving"));
  if (conflict) {
    await screen.findByText("Dismiss this transfer");
    fireEvent.click(screen.getByText("Open destination preview"));
  }
  await waitFor(() => expect(opened).toHaveBeenCalledWith(restoredChild));
  expect(archive).toHaveBeenCalledWith("source","child",api.transferFence(mission),
    {backend:"grok",model_override:"grok-4.6",model_effort:"high"});
  expect(close).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
  expect(stop).not.toHaveBeenCalled();
});

it.each([{parent_mission_id:"other"},{tags:[]},{id:"other"},{backend:"codex"},{model_override:"other"},
  {model_effort:"low"},{status:"acknowledged"},{superseded_by_mission_id:"other"}])(
  "checks restored fork identity before resuming %o", async changed => {
    const {archive,opened,fork,stop}=await resumeFixture(false,{...restoredChild,...changed});
    fireEvent.click(screen.getByText("Retry transfer"));
    await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
    expect(opened).not.toHaveBeenCalled();
    expect(archive).not.toHaveBeenCalled();
    expect(fork).not.toHaveBeenCalled();
    expect(stop).not.toHaveBeenCalled();
  });

it.each([{state_revision:21},{run_generation:5},{status:"active"},{superseded_by_mission_id:"other"}])(
  "never replays an uncertain fork against a changed source %o", async changed => {
    const {archive,opened,fork,stop}=await resumeFixture(false,restoredChild,
      {...mission,status:"interrupted",...changed},false);
    fireEvent.click(screen.getByText("Retry transfer"));
    await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
    expect(fork).not.toHaveBeenCalled();
    expect(stop).not.toHaveBeenCalled();
    expect(archive).not.toHaveBeenCalled();
    expect(opened).not.toHaveBeenCalled();
  });


it("requires fresh activity or settlement when Core copied an assistant answer", () => {
  const copied = [{kind:"text" as const,key:"a",text:"Old answer",live:false}];
  expect(destinationStartupOutcome(mission,copied)).toBe("pending");
  expect(destinationStartupOutcome(mission,[{...copied[0],live:true}])).toBe("running");
  expect(destinationStartupOutcome({...mission,status:"awaiting_user"},copied)).toBe("running");
});

it.each([404, 403, 503])("distinguishes a deleted saved destination from a failed read (%i)", async status => {
  const { archive, fork, stop, opened } = await resumeFixture(false);
  vi.mocked(api.getMission).mockRejectedValueOnce(new api.ApiError(status, '{"error":"mission_not_found"}'));
  fireEvent.click(screen.getByText("Retry transfer"));
  await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
  expect(api.getMission).toHaveBeenNthCalledWith(1, "child", { fresh: true, coreOnly: true, includeHistory: false });
  if (status === 404) {
    fireEvent.click(screen.getByText("Dismiss this transfer"));
    await waitFor(() => expect(transferForSource("source")).toBeUndefined());
    expect(api.getMission).toHaveBeenLastCalledWith("source", { fresh: true, coreOnly: true, includeHistory: false });
  } else {
    expect(screen.queryByText("Dismiss this transfer")).toBeNull();
    expect(transferForSource("source")?.destinationId).toBe("child");
  }
  expect(archive).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
  expect(stop).not.toHaveBeenCalled();
  expect(opened).not.toHaveBeenCalled();
});

it("allows review and dismissal when a duplicate fork belongs to another parent", async () => {
  const { archive, fork, stop, opened } = await resumeFixture(false, { ...restoredChild, parent_mission_id: "other" },
    { ...mission, status: "interrupted" }, false);
  fork.mockRestore();
  const fetcher = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(Response.json({ error: "mission_already_exists" }, { status: 409 }));
  fireEvent.click(screen.getByText("Retry transfer"));
  await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
  expect(fetcher).toHaveBeenCalledTimes(1);
  expect(api.getMission).toHaveBeenLastCalledWith("child", { fresh: true, coreOnly: true, includeHistory: false });
  expect(screen.getByText("Dismiss this transfer")).toBeTruthy();
  cleanup();
  resetTransfersForTest();
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={vi.fn()} onFork={opened} />);
  expect(transferForSource("source")?.destinationId).toBe("child");
  fireEvent.click(screen.getByText("Retry transfer"));
  await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
  expect(fetcher).toHaveBeenCalledTimes(1);
  fireEvent.click(screen.getByText("Dismiss this transfer"));
  await waitFor(() => expect(transferForSource("source")).toBeUndefined());
  expect(archive).not.toHaveBeenCalled();
  expect(stop).not.toHaveBeenCalled();
  expect(opened).not.toHaveBeenCalled();
});

it("does not mistake a missing source for a missing destination", async () => {
  const { archive, fork, stop } = await resumeFixture(false);
  vi.mocked(api.getMission).mockResolvedValueOnce(restoredChild).mockRejectedValueOnce(new api.ApiError(404, "missing source"));
  fireEvent.click(screen.getByText("Retry transfer"));
  await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
  expect(api.getMission).toHaveBeenLastCalledWith("source", { fresh: true, coreOnly: true, includeHistory: false });
  expect(screen.queryByText("Dismiss this transfer")).toBeNull();
  expect(archive).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
  expect(stop).not.toHaveBeenCalled();
});

it("does not overwrite a newer window's receipt on conflicting replay", async () => {
  const { transferScope } = await import("../src/forkTransfer");
  const { fork } = await resumeFixture(false, { ...restoredChild, parent_mission_id: "other" },
    { ...mission, status: "interrupted" }, false);
  fork.mockRestore();
  const key = transferScope("source");
  const newer = JSON.stringify({ ...JSON.parse(localStorage.getItem(key)!), fence: api.transferFence({ ...mission, state_revision: 21 }) });
  vi.spyOn(globalThis, "fetch").mockImplementationOnce(async () => {
    localStorage.setItem(key, newer);
    return Response.json({ error: "mission_already_exists" }, { status: 409 });
  });
  fireEvent.click(screen.getByText("Retry transfer"));
  await screen.findByText(/Saved transfer changed/);
  expect(localStorage.getItem(key)).toBe(newer);
  expect(screen.queryByText("Dismiss this transfer")).toBeNull();
});

it.each(["duplicate", "refused", "ready", "ready-other-window", "refused-newer-fence"] as const)(
  "ignores a late first fork result after another same-source transfer (%s)", async outcome => {
    const { putTransfer, transferScope } = await import("../src/forkTransfer");
    vi.spyOn(api, "getMission").mockImplementation(async id => id === mission.id
      ? { ...mission, status: "interrupted" }
      : { ...restoredChild, id, parent_mission_id: "other" });
    const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
    const opened = vi.fn();
    const key = transferScope(mission.id);
    let nextReceipt = "";
    let next: ReturnType<typeof transferForSource>;
    const fetcher = vi.spyOn(globalThis, "fetch").mockImplementationOnce(async () => {
      const first = transferForSource(mission.id)!;
      const payload = { ...first.payload, id: "new", idempotency_key: "new" };
      next = { ...first, payload };
      if (outcome === "refused-newer-fence") {
        const newer = JSON.parse(localStorage.getItem(key)!);
        newer.fence.expected_state_revision++;
        localStorage.setItem(key, JSON.stringify(newer));
      } else if (outcome === "ready-other-window") {
        localStorage.setItem(key, JSON.stringify({ ...JSON.parse(localStorage.getItem(key)!), payload }));
      } else {
        putTransfer(next);
      }
      nextReceipt = localStorage.getItem(key)!;
      if (outcome === "duplicate") return Response.json({ error: "mission_already_exists" }, { status: 409 });
      if (outcome.startsWith("refused")) return Response.json({ error: "denied" }, { status: 403 });
      return Response.json({ ...restoredChild, id: first.payload.id, backend: first.payload.backend });
    });
    render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
    fireEvent.click(screen.getByRole("menuitem", { name: "OpenCode" }));
    fireEvent.click(screen.getByRole("menuitem", { name: /Smart \(Default\)/ }));
    await waitFor(() => expect(fetcher).toHaveBeenCalledOnce());
    await waitFor(() => expect(screen.queryByText("Transferring…")).toBeNull());
    expect(nextReceipt).toContain(outcome === "refused-newer-fence" ? '"expected_state_revision":21' : '"id":"new"');
    expect(localStorage.getItem(key)).toBe(nextReceipt);
    if (outcome !== "ready-other-window" && outcome !== "refused-newer-fence") expect(transferForSource(mission.id)).toBe(next);
    expect(opened).not.toHaveBeenCalled();
    expect(archive).not.toHaveBeenCalled();
  });

async function pendingWatch() {
  const { putTransfer, transferScope, watchTransferDestination } = await import("../src/forkTransfer");
  const stream = await import("../src/stream");
  const child = { ...mission, id: "child", backend: "codex", model_override: "gpt-6-astra", tags: ["fork-of:source"] };
  const stopped = { ...mission, status: "interrupted" };
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  const fork = vi.spyOn(forkApi, "forkMission");
  const read = vi.spyOn(api, "getMission").mockResolvedValue(stopped);
  vi.spyOn(stream, "getMissionEventPage").mockRejectedValue(new Error("offline"));
  putTransfer({ sourceId: mission.id, destination: child, targetSignature: "sig", fence: api.transferFence(stopped),
    payload: { id: child.id, idempotency_key: child.id, backend: child.backend, model_override: child.model_override, model_effort: "" },
    stage: "destination_starting", archiveState: "idle" });
  watchTransferDestination(mission.id, child.id);
  const key = transferScope(mission.id);
  const saved = localStorage.getItem(key)!;
  const replace = () => {
    const other = JSON.parse(saved);
    other.fence.expected_state_revision++;
    const newer = JSON.stringify(other);
    localStorage.setItem(key, newer);
    return newer;
  };
  return { child, stopped, read, archive, fork, key, saved, replace };
}

it("a deleted live destination permits review and dismissal without reload", async () => {
  vi.useFakeTimers();
  try {
    const { read, archive, fork, saved, key } = await pendingWatch();
    read.mockRejectedValueOnce(new api.ApiError(404, "missing"));
    await vi.advanceTimersByTimeAsync(60_000);
    expect(read).toHaveBeenCalledOnce();
    expect(read).toHaveBeenCalledWith("child", { fresh: true, coreOnly: true, includeHistory: false });
    expect(localStorage.getItem(key)).toBe(saved);
    render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
    fireEvent.click(screen.getByText("Dismiss this transfer"));
    await vi.advanceTimersByTimeAsync(10);
    expect(transferForSource(mission.id)).toBeUndefined();
    expect(localStorage.getItem(key)).toBeNull();
    expect(archive).not.toHaveBeenCalled();
    expect(fork).not.toHaveBeenCalled();
  } finally { vi.useRealTimers(); }
});

it.each(["manual", "stream"])("after the polling limit, %s can still confirm the original child", async via => {
  vi.useFakeTimers();
  try {
    const { child, read, archive, fork, saved, key, stopped } = await pendingWatch();
    read.mockRejectedValueOnce(new api.ApiError(403, "forbidden")).mockRejectedValue(new Error("offline"));
    await vi.advanceTimersByTimeAsync(60_000);
    expect(read).toHaveBeenCalledTimes(10);
    expect(localStorage.getItem(key)).toBe(saved);
    expect(archive).not.toHaveBeenCalled();
    render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
    expect(screen.queryByText("Dismiss this transfer")).toBeNull();
    const ready = { ...child, status: "awaiting_user" };
    read.mockImplementation(async id => id === child.id ? ready : stopped);
    if (via === "manual") fireEvent.click(screen.getByText("Check destination"));
    else observeTransferDestination(ready);
    await vi.advanceTimersByTimeAsync(60_000);
    expect(archive).toHaveBeenCalledOnce();
    expect(fork).not.toHaveBeenCalled();
    expect(transferForSource(mission.id)?.archiveState).toBe("archived");
  } finally { vi.useRealTimers(); }
});

it.each(["deleted", "ready", "failed", "snapshot", "archive"])("keeps a newer stop receipt during %s", async phase => {
  vi.useFakeTimers();
  try {
    const { child, read, archive, key, replace, stopped } = await pendingWatch();
    let newer = "";
    if (phase === "snapshot") read.mockImplementationOnce(async () => { newer = replace(); return stopped; });
    else if (phase === "archive") archive.mockImplementationOnce(async () => { newer = replace(); });
    else newer = replace();
    if (phase === "deleted") read.mockRejectedValueOnce(new api.ApiError(404, "missing"));
    else observeTransferDestination({ ...child, status: phase === "failed" ? "failed" : "awaiting_user" });
    await vi.advanceTimersByTimeAsync(60_000);
    expect(archive).toHaveBeenCalledTimes(phase === "archive" ? 1 : 0);
    expect(newer).not.toBe("");
    expect(localStorage.getItem(key)).toBe(newer);
    expect(transferForSource(mission.id)?.conflict).not.toBe(true);
  } finally { vi.useRealTimers(); }
});

it.each(["before stop", "after stop"])("a concurrent receipt %s cannot be replaced by a first fork", async when => {
  const { transferScope } = await import("../src/forkTransfer");
  const key = transferScope(mission.id);
  const stopped = { ...mission, status: "interrupted", state_revision: 22, run_generation: 5 };
  const cancel = vi.spyOn(forkApi, "cancelTransferSource").mockResolvedValue(api.transferFence(stopped));
  const fork = vi.spyOn(forkApi, "forkMission");
  vi.spyOn(api, "getMission").mockImplementation(async () => {
    if (when === "before stop" || cancel.mock.calls.length) localStorage.setItem(key, "newer");
    return cancel.mock.calls.length ? stopped : mission;
  });
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await screen.findByText(/Saved transfer changed/);
  expect(cancel).toHaveBeenCalledTimes(when === "before stop" ? 0 : 1);
  expect(fork).not.toHaveBeenCalled();
  expect(localStorage.getItem(key)).toBe("newer");
});

it("does not start a transfer when no cross-window lock can be obtained", async () => {
  vi.mocked(transfer.withTransferLock).mockRestore();
  const read = vi.spyOn(api, "getMission");
  const fork = vi.spyOn(forkApi, "forkMission");
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await waitFor(() => expect(screen.getAllByText(/cannot coordinate multiple windows/).length).toBeGreaterThan(0));
  expect(read).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
});

it.each(["dispose", "switch back"])("a late lock cannot start a previous picker action after %s", async change => {
  let resume!: () => Promise<void>;
  vi.mocked(transfer.withTransferLock).mockImplementationOnce(run => new Promise(resolve => {
    resume = async () => { await run(); resolve(); };
  }));
  const read = vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  const fork = vi.spyOn(forkApi, "forkMission").mockRejectedValue(new Error("unexpected dispatch"));
  const [selected, setSelected] = createSignal(mission);
  const ui = render(() => <ForkMission mission={selected()} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  if (change === "dispose") ui.unmount();
  else {
    setSelected({ ...mission, id: "other" });
    setSelected(mission);
  }
  await resume();
  expect.soft(read).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
  expect(transferForSource(mission.id)).toBeUndefined();
});

it.each(["read", "stop", "fork", "replay", "reconnect", "switch", "switch back"])("closing during %s keeps only acknowledged effects for the original source", async phase => {
  const key = transfer.transferScope(mission.id);
  const stopped = { ...mission, status: "interrupted", state_revision: 22, run_generation: 5 };
  let release!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  let child = restoredChild;
  const read = vi.spyOn(api, "getMission").mockImplementation(async id => {
    if (id === child.id) return child;
    if (phase === "read" || phase === "replay") await gate;
    return cancel.mock.calls.length || phase === "replay" ? stopped : mission;
  });
  const cancel = vi.spyOn(forkApi, "cancelTransferSource").mockImplementation(async () => {
    if (phase === "stop") await gate;
    return api.transferFence(stopped);
  });
  const fork = vi.spyOn(forkApi, "forkMission").mockImplementation(async (_, body) => {
    child = { ...restoredChild, id: body.id! };
    await gate;
    return child;
  });
  const archive = vi.spyOn(api, "archiveMission").mockResolvedValue(undefined);
  const opened = vi.fn();
  const [selected, setSelected] = createSignal(mission);
  const menu = () => render(() => <ForkMission mission={selected()} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  if (phase === "replay") transfer.putTransfer({ sourceId: mission.id, targetSignature: "sig", fence: api.transferFence(stopped),
    payload: { id: "child", idempotency_key: "child", backend: "grok", model_override: "grok-4.6", model_effort: "" },
    stage: "source_stopped", archiveState: "idle" });
  const ui = menu();
  if (phase === "replay") fireEvent.click(await screen.findByText("Retry transfer"));
  else {
    fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
    fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  }
  const created = phase === "fork" || phase === "reconnect" || phase.startsWith("switch");
  await waitFor(() => expect(created ? fork : phase === "stop" ? cancel : read).toHaveBeenCalledOnce());
  const previous = localStorage.getItem(key);
  if (phase.startsWith("switch")) {
    setSelected({ ...mission, id: "other" });
    if (phase === "switch back") setSelected(mission);
  } else ui.unmount();
  if (phase === "reconnect") vi.spyOn(api, "connectionVersion").mockReturnValue(api.connectionVersion() + 1);
  release();
  await vi.mocked(transfer.withTransferLock).mock.results[0].value;
  expect(opened).not.toHaveBeenCalled();
  expect(archive).not.toHaveBeenCalled();
  expect(fork).toHaveBeenCalledTimes(created ? 1 : 0);
  expect(cancel).toHaveBeenCalledTimes(phase === "stop" || created ? 1 : 0);
  if (phase === "reconnect" || phase === "replay") expect(localStorage.getItem(key)).toBe(previous);
  if (phase === "read") {
    expect(transferForSource(mission.id)).toBeUndefined();
    expect(localStorage.getItem(key)).toBeNull();
    return;
  }
  const receipt = JSON.parse(localStorage.getItem(key)!);
  expect(receipt).toMatchObject({ started: false, fence: api.transferFence(stopped) });
  expect(receipt.destinationId).toBe(phase === "fork" || phase.startsWith("switch") ? child.id : undefined);
  if (phase.startsWith("switch")) {
    expect(localStorage.getItem(transfer.transferScope("other"))).toBeNull();
    ui.unmount();
    setSelected(mission);
  }
  if (phase === "reconnect") return;
  resetTransfersForTest();
  menu();
  fireEvent.click(await screen.findByText("Retry transfer"));
  await waitFor(() => expect(opened).toHaveBeenCalledWith(child));
  expect(fork).toHaveBeenCalledOnce();
  expect(fork.mock.calls[0][1]).toEqual(receipt.payload);
  expect(cancel).toHaveBeenCalledTimes(phase === "replay" ? 0 : 1);
});

it.each(["preview", "dismiss", "replace receipt"])("reject stale picker actions after a delay (%s)", async action => {
  const attempt = transfer.putTransfer({ sourceId: mission.id, targetSignature: "sig", fence: api.transferFence(mission),
    payload: { id: "child", idempotency_key: "child", backend: "grok", model_override: "grok-4.6", model_effort: "" },
    stage: "source_stopped", archiveState: "idle", conflict: true, destinationId: "child" });
  const key = transfer.transferScope(mission.id);
  const original = localStorage.getItem(key);
  let release!: () => void;
  const gate = new Promise<void>(resolve => { release = resolve; });
  const read = vi.spyOn(api, "getMission").mockImplementation(async id => {
    await gate;
    return id === "child" ? restoredChild : mission;
  });
  const opened = vi.fn();
  const ui = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={opened} />);
  fireEvent.click(await screen.findByText(action === "dismiss" ? "Dismiss this transfer" : "Open destination preview"));
  expect(read).toHaveBeenCalledOnce();
  let expected = original;
  if (action === "preview") localStorage.setItem("orb.apiUrl", "https://other.invalid");
  else if (action === "replace receipt") {
    const next = { ...JSON.parse(original!), destinationId: "newer" };
    expected = JSON.stringify(next);
    localStorage.setItem(key, expected);
  } else ui.unmount();
  release();
  await read.mock.results[0].value;
  await new Promise(resolve => setTimeout(resolve, 0));
  expect(opened).not.toHaveBeenCalled();
  expect(localStorage.getItem(key)).toBe(expected);
  if (action === "dismiss") expect(transferForSource(mission.id)).toBe(attempt);
});

it("a new connection cannot inherit a refused transfer's error or UUID", async () => {
  vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  const fork = vi.spyOn(forkApi, "forkMission").mockRejectedValue(new api.ApiError(400, "old rejection"));
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  const choose = async () => {
    fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
    fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
    await vi.mocked(transfer.withTransferLock).mock.results.at(-1)!.value;
  };
  await choose();
  expect(screen.queryAllByText(/old rejection/).length).toBeGreaterThan(0);
  localStorage.setItem("orb.apiUrl", "https://other.invalid");
  api.bumpConnectionVersion(v => v + 1);
  expect.soft(screen.queryAllByText(/old rejection/)).toHaveLength(0);
  await choose();
  expect(fork).toHaveBeenCalledTimes(2);
  expect(fork.mock.calls[0][1].id).not.toBe(fork.mock.calls[1][1].id);
});

it("closing during local fork preparation keeps an unmodified retry receipt", async () => {
  const local = await import("../src/localFork");
  vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  const fork = vi.spyOn(forkApi, "forkMission");
  const ui = render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  let saved: transfer.HarnessTransfer | undefined;
  vi.spyOn(local, "forkWithLocalBinding").mockImplementationOnce(async (_, __, check) => {
    saved = transferForSource(mission.id);
    ui.unmount();
    check!();
    throw new Error("unexpected dispatch");
  });
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await vi.mocked(transfer.withTransferLock).mock.results[0].value;
  expect(fork).not.toHaveBeenCalled();
  expect(saved?.stage).toBe("source_stopped");
  expect(transferForSource(mission.id)).toBe(saved);
  transfer.checkPending(saved!);
});

it("a stale picker cannot start a transfer on an endpoint selected by another window", async () => {
  const read = vi.spyOn(api, "getMission").mockResolvedValue({ ...mission, status: "interrupted" });
  const fork = vi.spyOn(forkApi, "forkMission").mockRejectedValue(new Error("unexpected dispatch"));
  render(() => <ForkMission mission={mission} choices={choices} destination="Core" onClose={() => {}} onFork={() => {}} />);
  fireEvent.click(screen.getByRole("menuitem", { name: "Grok Build" }));
  localStorage.setItem("orb.apiUrl", "https://other.invalid");
  fireEvent.click(screen.getByRole("menuitem", { name: /Grok 4.6/ }));
  await vi.mocked(transfer.withTransferLock).mock.results[0]?.value;
  expect(read).not.toHaveBeenCalled();
  expect(fork).not.toHaveBeenCalled();
});

it.each(["before stop", "before archive", "during stop"])(
  "closing a manual archive retry %s prevents further dispatch and retains acknowledged fences", async phase => {
    const { stop, archive, opened } = await resumeFixture(true);
    const key = transfer.transferScope(mission.id);
    const original = JSON.parse(localStorage.getItem(key)!);
    const stopped = { ...mission, status: "interrupted", state_revision: 22, run_generation: 5 };
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    vi.mocked(api.getMission).mockImplementationOnce(async () => {
      if (phase !== "during stop") await gate;
      return phase === "before archive" ? { ...mission, status: "interrupted" } : mission;
    }).mockResolvedValueOnce(stopped);
    stop.mockImplementation(async () => {
      await gate;
      return api.transferFence(stopped);
    });
    fireEvent.click(screen.getByText("Retry archiving"));
    await waitFor(() => expect(phase === "during stop" ? stop : api.getMission).toHaveBeenCalledOnce());
    cleanup();
    release();
    await waitFor(() => expect(transferForSource(mission.id)?.archiveState).not.toBe("archiving"));
    expect.soft(stop).toHaveBeenCalledTimes(phase === "during stop" ? 1 : 0);
    expect.soft(archive).not.toHaveBeenCalled();
    expect(opened).not.toHaveBeenCalled();
    expect(transferForSource(mission.id)?.archiveState).toBe("failed");
    expect(JSON.parse(localStorage.getItem(key)!)).toEqual({ ...original,
      fence: phase === "during stop" ? api.transferFence(stopped) : original.fence });
  });
