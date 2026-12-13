import { cleanup, fireEvent, render, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { ApiError, type Mission } from "../src/api";
import { FilePanelProvider } from "../src/FilePanel";
import { MdView } from "../src/Markdown";

const label = "Interactive 3D comparison — nine swimming loops";
const paths = ["comparison.html", "report.md", "review.zip"].map(name => "runs_nat/phase_dev_28/" + name);
const messages = paths.map((path, i) => `- <file path="${path}" name="${[label, "Report", "Archive"][i]}" />`).join("\n");
type Request = { action: string; path?: string; paths?: string[]; source: string; source_revision?: string };
const calls: Request[] = [];
let state: "ready" | "core-changed" | "other-conflict" | "changed" | "offline" | "expired" | "incomplete" | "root-error" | "pending" | "missing" = "ready";

vi.mock("../src/api", async (original) => ({
  ...await original<typeof import("../src/api")>(),
  api: vi.fn(async (path: string, init?: RequestInit) => {
    if (path !== "/api/file-resources") return {};
    const q: Request = JSON.parse(String(init?.body));
    calls.push(q);
    if (q.action === "roots" && state === "root-error") throw new ApiError(502, "private location");
    if (q.action === "roots") return { sources: [
      ...(state === "pending" ? [] : [{ id: "workspace", label: "Mission workspace", available: state !== "offline", machine: "worker", source_revision: "v1" }]),
      { id: "context", label: "Project files", available: true, source_revision: "context" },
    ] };
    const source_revision = q.source === "workspace" ? "v1" : "context";
    if (q.action === "resolve") {
      if (q.source === "workspace" && (state === "core-changed" || state === "other-conflict")) {
        const message = state === "core-changed" ? "File source changed" : "Workspace or file is unavailable";
        throw new ApiError(409, JSON.stringify({ error: message, message }));
      }
      if (state === "changed" && q.source === "workspace") throw new ApiError(409, "File source changed");
      if (state === "expired" && q.source === "workspace") throw new ApiError(410, "private location");
      if (state === "incomplete" && q.source === "workspace") return { source_revision, results: [] };
      return { source_revision, results: q.paths!.map(reference => ({ reference,
        matches: q.source === "workspace" && state === "ready" && paths.includes(reference)
          ? [{ path: reference, name: reference.split("/").pop(), kind: "file" }] : [],
      })) };
    }
    return { source_revision, content: "document", size: 8, truncated: false, binary: false };
  }),
}));

afterEach(() => {
  cleanup();
  sessionStorage.clear();
  calls.length = 0;
  state = "ready";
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
