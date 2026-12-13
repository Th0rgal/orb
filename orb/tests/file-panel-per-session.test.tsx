import { createSignal, useContext } from "solid-js";
import { render, waitFor, cleanup } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import { FilePanelProvider } from "../src/FilePanel";
import { FileReferenceContext, type ReferenceResolver } from "../src/fileReferenceContext";
import type { Mission } from "../src/api";

type Op = { source?: string; paths?: string[]; mission_id?: string; action: string; path?: string };
const requests: Op[] = [];
let pendingResolve: Promise<void> | undefined;
// Each mission's workspace holds only its own files.
const files: Record<string, Record<string, string>> = {
  A: { "a-only.md": "# Alpha file" },
  B: { "b-only.md": "# Beta file" },
  C: {},
  E: { "docs/preview.md": "![Diagram](assets/hero.svg)" },
};

vi.mock("../src/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../src/api")>();
  return {
    ...actual,
    getProjectController: vi.fn(async () => ({ settings: {} })),
    getProjectCron: vi.fn(async () => ({ settings: {} })),
    api: vi.fn(async (path: string, init?: RequestInit) => {
      if (path !== "/api/file-resources") return {};
      const q = JSON.parse(String(init?.body)) as Op;
      requests.push(q);
      if (q.action === "roots")
        return { sources: [{ id: "workspace", label: "Workspace", available: true }] };
      if (q.action === "list")
        return {
          entries: q.path ? [] : Object.keys(files[q.mission_id!] ?? {}).map((name) => ({ name, path: name, kind: "file" })),
        };
      if (q.action === "resolve") await pendingResolve;
      if (q.action === "resolve" && ["E", "F"].includes(q.mission_id!))
        return { results: q.paths!.map(reference => ({ reference, matches:
          reference === "docs/assets/hero.svg" ? [ref(reference)] : [] })) };
      if (q.action === "download" && q.path === "docs/assets/hero.svg")
        return { bytes: [...new TextEncoder().encode("<svg/>")], size: 6 };
      if (q.action === "read") {
        const content = files[q.mission_id!]?.[q.path!];
        if (content === undefined)
          throw new actual.ApiError(404, '{"error":"File not found","message":"File not found"}');
        return { content, size: content.length, binary: false, truncated: false };
      }
      return { entries: [] };
    }),
  };
});

afterEach(() => {
  cleanup();
  sessionStorage.clear();
  pendingResolve = undefined;
  requests.length = 0;
  vi.unstubAllGlobals();
});

const mission = (id: string) => ({ id, status: "active", title: id }) as unknown as Mission;
const ref = (path: string) => ({ source: "workspace", path, name: path, kind: "file" });

function mount(initial: string) {
  const [current, setCurrent] = createSignal(initial);
  let resolver!: ReferenceResolver;
  const Capture = () => {
    resolver = useContext(FileReferenceContext)!;
    return null;
  };
  const view = render(() => (
    <div class="app">
      <FilePanelProvider missionOpen={current()} scope={{ mission: mission(current()) }}>
        <div class="chat" />
        <Capture />
      </FilePanelProvider>
    </div>
  ));
  const panel = () => view.container.querySelector(".file-panel:not(.btw-sidebar)");
  return { ...view, setCurrent, resolver: () => resolver, panel };
}

const reads = (missionId: string, path: string) =>
  requests.filter((r) => r.action === "read" && r.mission_id === missionId && r.path === path);

it("keeps the file panel per session and never reads one session's file in another workspace", async () => {
  const ui = mount("A");
  ui.resolver().open([ref("a-only.md")]);
  await waitFor(() => expect(ui.getByText("Alpha file")).toBeTruthy());

  // Switch to B, which never opened the panel.
  ui.setCurrent("B");
  await new Promise((r) => setTimeout(r, 50));
  expect(reads("B", "a-only.md")).toEqual([]);
  expect(ui.panel()).toBeNull();
  expect(ui.queryByText(/File not found/)).toBeNull();

  // B gets its own file.
  ui.resolver().open([ref("b-only.md")]);
  await waitFor(() => expect(ui.getByText("Beta file")).toBeTruthy());

  // Back to A: A's file is restored from A's workspace.
  const before = reads("A", "a-only.md").length;
  ui.setCurrent("A");
  await waitFor(() => expect(ui.getByText("Alpha file")).toBeTruthy());
  expect(reads("A", "a-only.md").length).toBe(before + 1);
  expect(ui.panel()).not.toBeNull();

  // And B again restores B's own state.
  ui.setCurrent("B");
  await waitFor(() => expect(ui.getByText("Beta file")).toBeTruthy());
  expect(reads("B", "a-only.md")).toEqual([]);
  expect(reads("A", "b-only.md")).toEqual([]);
});

it("a remembered file that no longer exists degrades to the empty panel, not a raw 404", async () => {
  const ui = mount("C");
  ui.resolver().open([ref("gone.md")]);
  await waitFor(() => expect(reads("C", "gone.md").length).toBe(1));
  await waitFor(() => expect(ui.getByText(/no longer exists/)).toBeTruthy());
  expect(ui.queryByText(/"error"/)).toBeNull();
  expect(ui.queryByText(/Couldn’t open files/)).toBeNull();
  expect(ui.getByRole("button", { name: "Open File" })).toBeTruthy();
});

it("reads linked reports without listing protected ancestors on open or session restore", async () => {
  const path = ".gemini/antigravity-cli/brain/594562be-1694-4cc4-84f3-48361d75c4a1/report.md";
  files.D = { [path]: "# Linked report" };
  const ui = mount("D");
  ui.resolver().open([ref(path)]);
  await waitFor(() => expect(ui.getByText("Linked report")).toBeTruthy());
  const protectedLists = () => requests.filter(q => q.action === "list" && q.path?.startsWith(".gemini"));
  expect(protectedLists()).toEqual([]);
  ui.setCurrent("B");
  const key = Object.keys(sessionStorage).find(k => k.startsWith("orb.files:") && sessionStorage.getItem(k)?.includes(path))!;
  const saved = JSON.parse(sessionStorage.getItem(key)!);
  saved.expanded.push("workspace:.gemini", "workspace:.gemini/antigravity-cli/brain");
  sessionStorage.setItem(key, JSON.stringify(saved));
  ui.setCurrent("D");
  await waitFor(() => expect(ui.getByText("Linked report")).toBeTruthy());
  expect(reads("D", path)).toHaveLength(2);
  expect(protectedLists()).toEqual([]);
});

it("loads Markdown images relative to the selected document in its own workspace", async () => {
  const ui = mount("E");
  ui.resolver().open([ref("docs/preview.md")]);
  await waitFor(() => expect(ui.panel()?.querySelector('img[alt="Diagram"]')?.getAttribute("src"))
    .toMatch(/^data:image[/]svg/));
  expect(requests.filter(q => q.action === "download")).toMatchObject([
    { mission_id: "E", path: "docs/assets/hero.svg" },
  ]);
});

it("does not reuse a document image for another source or mission", async () => {
  const { createFileClient } = await import("../src/fileResources");
  const path = "docs/assets/hero.svg";
  const first = createFileClient({ mission: mission("E") });
  await first.roots();
  expect(await first.loadImage(path, async () => [ref(path)], "workspace")).toMatch(/^data:image[/]svg/);
  const fetchImage = vi.fn();
  vi.stubGlobal("fetch", fetchImage);
  const missing = vi.fn(async () => []);
  expect(await first.loadImage(path, missing, "context")).toBeNull();
  const second = createFileClient({ mission: mission("B") });
  expect(await second.loadImage(path, missing, "workspace")).toBeNull();
  expect(missing).toHaveBeenCalledTimes(2);
  expect(fetchImage).not.toHaveBeenCalled();
});

it("drops a pending document lookup after switching missions", async () => {
  files.F = files.E;
  let release!: () => void;
  pendingResolve = new Promise<void>(resolve => { release = resolve; });
  const ui = mount("F");
  ui.resolver().open([ref("docs/preview.md")]);
  await waitFor(() => expect(requests.some(q => q.action === "resolve")).toBe(true));
  ui.setCurrent("B");
  ui.resolver().open([ref("b-only.md")]);
  release();
  await waitFor(() => expect(ui.getByText("Beta file")).toBeTruthy());
  expect(requests.filter(q => q.action === "download")).toEqual([]);
});
