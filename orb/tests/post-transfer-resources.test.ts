import { createComponent, createSignal } from "solid-js";
import { cleanup, fireEvent, render, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import * as api from "../src/api";
import { FilePanelProvider } from "../src/FilePanel";
import { MdView } from "../src/Markdown";
import { stageRemoteImages } from "../src/imageAttachments";
import { mergeMission } from "../src/missionHierarchy";
import { latestVersionId } from "../src/missionTree";

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  sessionStorage.clear();
});

it.each(["transfer", "successor"])("follows the active workspace after a %s", async transition => {
  const source = { id: transition, status: "completed", placement_revision: 1, remote_node_id: "A",
    remote_job: { node_id: "A" } } as api.Mission;
  const [missions, publish] = createSignal([source]);
  const lookup = (id: string) => missions().find(m => m.id === id);
  const active = () => lookup(latestVersionId(source.id, lookup))!;
  const uploadPath = `docs/${transition}.png`;
  const calls: string[] = [];
  vi.spyOn(api, "api").mockImplementation(async (url, opts) => {
    if (url !== "/api/uploads" && url !== "/api/file-resources") return [];
    const op = JSON.parse(String(opts?.body));
    if (url === "/api/uploads") {
      calls.push(`upload:${op.node_id}`);
      return { path: uploadPath };
    }
    // The server only knows the requested mission, never the UI's selected id.
    const mission = lookup(op.mission_id)!;
    const node = mission.remote_node_id!;
    const source_revision = `${mission.id}:${mission.placement_revision}:${node}`;
    if (op.action === "roots") return { sources: [
      { id: "workspace", label: "Files", available: true, machine: node, source_revision },
    ] };
    expect(op.source_revision).toBe(source_revision);
    expect(op.source).toBe("workspace");
    if (op.action === "resolve") return { source_revision, results: op.paths.map((path: string) =>
      ({ reference: path, matches: [{ path, name: path.split("/").at(-1), kind: "file" }] })) };
    if (op.action === "read" || op.action === "download")
      calls.push(`${op.action}:${op.path}:${source_revision}`);
    if (op.action === "download") return { source_revision, bytes: [node.charCodeAt(0)], size: 1 };
    return { source_revision, content: node, size: 1, binary: false, truncated: false };
  });
  const image = (data: string) => ({ id: data, name: "upload.png", type: "image/png",
    dataUrl: `data:image/png;base64,${btoa(data)}` });
  const [path] = await stageRemoteImages([image("first")], active());
  const text = `<file path="src/main.ts" name="Source" />\n\n[Guide](docs/guide.md)\n\n![Upload](${path})\n\n![Plot](docs/plot.png) ![Copy](docs/plot.png)`;
  const view = render(() => createComponent(FilePanelProvider, {
    get scope() { return { mission: active() }; },
    get children() { return createComponent(MdView, { text }); },
  }));
  async function check(node: string, revision: string, upload: string) {
    await waitFor(() => {
      for (const alt of ["Plot", "Copy"])
        expect(view.container.querySelector(`img[alt="${alt}"]`)?.getAttribute("src")).toBe(image(node).dataUrl);
      expect(view.container.querySelector('img[alt="Upload"]')?.getAttribute("src")).toBe(image(upload).dataUrl);
    });
    for (const [label, file] of [["Source", "src/main.ts"], ["Guide", "docs/guide.md"]]) {
      fireEvent.click(view.getByRole("button", { name: label }));
      await waitFor(() => expect(calls).toContain(`read:${file}:${revision}`));
    }
  }
  await check("A", `${source.id}:1:A`, "first");
  const nextId = transition === "transfer" ? source.id : "replacement";
  if (transition === "transfer") {
    publish([mergeMission(source, { id: source.id, placement_revision: 2, remote_node_id: "B",
      machine_transfer: { id: "move", destination: { kind: "node", id: "B" } } as api.Mission["machine_transfer"] }, "partial")]);
  } else {
    publish([mergeMission(source, { id: source.id, status: "acknowledged", superseded_by_mission_id: nextId }, "partial"),
      { id: nextId, parent_mission_id: source.id, placement_revision: 2, remote_node_id: "B" } as api.Mission]);
  }
  expect(active().id).toBe(nextId);
  await check("B", `${nextId}:2:B`, "B");
  await stageRemoteImages([image("second")], active());
  expect(calls.filter(c => c.startsWith("upload:"))).toEqual(["upload:A", "upload:B"]);
  expect(calls.filter(c => c.startsWith("download:")).sort()).toEqual([
    `download:docs/plot.png:${source.id}:1:A`, `download:docs/plot.png:${nextId}:2:B`,
    `download:${path}:${nextId}:2:B`,
  ].sort());
});
