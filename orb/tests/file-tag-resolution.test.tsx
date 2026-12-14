import { createSignal, Show } from "solid-js";
import { saveBlob } from "../src/saveFile";
import { cleanup, fireEvent, render, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { ApiError, type Mission } from "../src/api";
import { FilePanelProvider } from "../src/FilePanel";
import { MdView } from "../src/Markdown";

const label = "Interactive 3D comparison — nine swimming loops";
const paths = ["output/first/comparison.html", "output/archive/REPORT.md", "output/archive/review.zip"];
const later = ["output/revised/comparison.html", "output/revised/REPORT.md"];
const update = later.map((path, i) => `- <file path="${path}" name="${i ? "Updated report" : "Updated comparison"}" />`).join("\n");
const messages = paths.map((path, i) => `- <file path="${path}" name="${[label, "Report", "Archive"][i]}" />`).join("\n");
type Request = { mission_id: string; action: string; path?: string; paths?: string[]; source: string; source_revision?: string };
const calls: Request[] = [];
let revision = "v1";
let state: "ready" | "core-changed" | "other-conflict" | "changed" | "offline" | "expired" | "incomplete" | "root-error" | "pending" | "missing" = "ready";

vi.mock("../src/saveFile", async original => ({
  ...await original<typeof import("../src/saveFile")>(),
  saveBlob: vi.fn().mockResolvedValue(true),
}));

vi.mock("../src/api", async (original) => ({
  ...await original<typeof import("../src/api")>(),
  api: vi.fn(async (path: string, init?: RequestInit) => {
    if (path !== "/api/file-resources") return {};
    const q: Request = JSON.parse(String(init?.body));
    calls.push(q);
    if (q.action === "roots" && state === "root-error") throw new ApiError(502, "private location");
    if (q.action === "roots") return { sources: [
      ...(state === "pending" ? [] : [{ id: "workspace", label: "Mission workspace", available: state !== "offline", machine: "worker", source_revision: revision }]),
      { id: "context", label: "Project files", available: true, source_revision: "context" },
    ] };
    const source_revision = q.source === "workspace" ? revision : "context";
    if (q.action === "resolve") {
      if (q.source === "workspace" && (state === "core-changed" || state === "other-conflict")) {
        const message = state === "core-changed" ? "File source changed" : "Workspace or file is unavailable";
        throw new ApiError(409, JSON.stringify({ error: message, message }));
      }
      if (state === "changed" && q.source === "workspace") throw new ApiError(409, "File source changed");
      if (state === "expired" && q.source === "workspace") throw new ApiError(410, "private location");
      if (state === "incomplete" && q.source === "workspace") return { source_revision, results: [] };
      return { source_revision, results: q.paths!.map(reference => ({ reference,
        matches: q.source === "workspace" && state === "ready" && [...paths, ...later].includes(reference)
          ? [{ path: reference, name: reference.split("/").pop(), kind: "file" }] : [],
      })) };
    }
    if (q.action === "download") return { source_revision, bytes: [80, 75, 3, 4], size: 4, next: 4 };
    return { source_revision, content: "document", size: 8, truncated: false, binary: false };
  }),
}));

afterEach(() => {
  cleanup();
  vi.mocked(saveBlob).mockClear();
  sessionStorage.clear();
  calls.length = 0;
  state = "ready";
  revision = "v1";
});

function mount() {
  return render(() => <FilePanelProvider scope={{ mission: { id: "nat" } as Mission }}>
    <MdView text={messages} />
  </FilePanelProvider>);
}

it("resolves all three bullet tags against the same revision and opens the HTML", async () => {
  const view = mount();
  await waitFor(() => expect(view.container.querySelectorAll("li .file-reference:not(.file-link-unresolved)")).toHaveLength(3));
  expect(calls.find(q => q.action === "resolve" && q.source === "workspace")).toMatchObject({ paths, source_revision: "v1" });
  fireEvent.click(view.getByRole("button", { name: label }));
  await waitFor(() => expect(calls.find(q => q.action === "read")).toMatchObject({ source: "workspace", path: paths[0], source_revision: "v1" }));
});

it.each([
  ["offline", "worker is offline or unreachable"],
  ["changed", "Workspace changed"],
  ["core-changed", "Workspace changed"],
  ["other-conflict", "Could not check the workspace"],
  ["expired", "no longer keeps"],
  ["incomplete", "Could not check the workspace"],
  ["root-error", "Could not check the workspace"],
  ["missing", "Not found in this mission's workspace"],
] as const)("distinguishes the %s workspace response on explicit lookup", async (status, message) => {
  state = status;
  const view = mount();
  fireEvent.click(view.getByRole("button", { name: label }));
  const alert = await view.findByRole("alert");
  expect(alert.textContent).toContain(message);
  expect(alert.textContent).not.toContain("private location");
  expect(calls.some(q => q.action === "read")).toBe(false);
});

it("rediscovers the workspace after a context-only result", async () => {
  state = "pending";
  const view = mount();
  fireEvent.click(view.getByRole("button", { name: "Report" }));
  const alert = await view.findByRole("alert");
  state = "ready";
  fireEvent.click(view.getByRole("button", { name: "Retry" }));
  await waitFor(() => expect(calls.find(q => q.action === "read")).toMatchObject({ path: paths[1], source_revision: "v1" }));
  expect(alert.isConnected).toBe(false);
});

it.each([
  { id: "initial", transfer: false },
  { id: "initial", transfer: true },
  { id: "successor", transfer: false },
])("keeps filenames distinct after reopening revision v2 on $id (transfer=$transfer)", async ({ id, transfer }) => {
  const [received, receive] = createSignal(false);
  const open = (missionId: string, moved = false) => render(() => <FilePanelProvider scope={{ mission: {
    id: missionId,
    machine_transfer: moved ? { id: "move", destination: { kind: "node", id: "second" } } : undefined,
  } as Mission }}>
    <MdView text={messages} />
    <Show when={received()}><MdView text={update} /></Show>
  </FilePanelProvider>);
  const resolved = (view: ReturnType<typeof open>, count: number) =>
    waitFor(() => expect(view.container.querySelectorAll("li .file-reference:not(.file-link-unresolved)")).toHaveLength(count));

  const first = open("initial");
  await resolved(first, 3);
  receive(true);
  await resolved(first, 5);
  fireEvent.click(first.getByRole("button", { name: "Updated report" }));
  await waitFor(() => expect(calls.find(q => q.action === "read")).toMatchObject({
    mission_id: "initial", source: "workspace", source_revision: "v1", path: later[1],
  }));
  first.unmount();

  calls.length = 0;
  revision = "v2";
  const reopened = open(id, transfer);
  await resolved(reopened, 5);
  // Only the unchanged scope restores the previous report tab. It must
  // rediscover the revision before even that automatic read.
  if (id === "initial" && !transfer) {
    await waitFor(() => expect(calls.find(q => q.action === "read")).toMatchObject({
      mission_id: id, source: "workspace", source_revision: "v2", path: later[1],
    }));
    calls.length = 0;
  }
  fireEvent.click(reopened.getByRole("button", { name: "Updated comparison" }));
  await waitFor(() => expect(calls.find(q => q.action === "read")).toMatchObject({
    mission_id: id, source: "workspace", source_revision: "v2", path: later[0],
  }));
  fireEvent.click(reopened.getByRole("button", { name: "Updated report" }));
  await waitFor(() => expect(calls.filter(q => q.action === "read" && q.path === later[1])).toEqual([
    expect.objectContaining({ mission_id: id, source: "workspace", source_revision: "v2" }),
  ]));
  fireEvent.click(reopened.getByRole("button", { name: "Download review.zip" }));
  await waitFor(() => expect(saveBlob).toHaveBeenCalledWith(expect.objectContaining({ size: 4 }), "review.zip"));
  expect(calls.filter(q => q.action === "download")).toEqual([expect.objectContaining({
    mission_id: id, source: "workspace", source_revision: "v2", path: paths[2], offset: 0,
  })]);
});
