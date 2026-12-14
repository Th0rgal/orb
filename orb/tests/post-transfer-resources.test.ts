import { expect, it, vi } from "vitest";
import * as api from "../src/api";
import * as agents from "../src/localAgents";
import { createFileClient, fileScopeKey, parseFileTarget, relativeFilePath, splitFileReferences } from "../src/fileResources";
import { imagePreviewScope, rememberImagePreview } from "../src/imagePreviews";

it("reopens the same paths on B despite stale A placement, upload previews and downloaded images", async () => {
  const mission = { id: "transfer-test", remote_job: { node_id: "A" } } as api.Mission;
  const moved = { mission: { ...mission, machine_transfer: {
    id: "transfer-2", destination: { kind: "node", id: "B" },
  } } as api.Mission };
  expect(fileScopeKey(moved)).not.toBe(fileScopeKey({ mission }));
  let owner = "A";
  const calls: string[] = [];
  const binding = vi.spyOn(agents, "localBinding").mockImplementation(() => owner === "B"
    ? { harness: "codex", bin: "codex", cwd: "/old-workspace-on-A" } : undefined);
  const server = vi.spyOn(api, "api").mockImplementation(async (url, opts) => {
    if (url !== "/api/file-resources") return [];
    const op = JSON.parse(String(opts?.body));
    expect(op.mission_id).toBe(mission.id);
    const source_revision = `workspace-${owner}`;
    if (op.action === "roots") return { sources: [
      { id: "workspace", machine: owner, available: true, source_revision, path: "/work" },
    ] };
    expect(op.source_revision).toBe(source_revision);
    expect(op.source).toBe("workspace");
    calls.push([op.action, op.path ?? op.paths.join(","), op.source_revision].join(":"));
    if (op.action === "resolve") return { source_revision, results: op.paths.map((path: string) =>
      ({ reference: path, matches: [{ path, name: path.split("/").at(-1), kind: "file" }] })) };
    if (op.action === "read") return { source_revision, content: owner };
    return { source_revision, bytes: [owner.charCodeAt(0)], size: 1 };
  });
  const image = "docs/photo.png";
  const uploaded = "docs/upload.png";
  const preview = (node: string) => imagePreviewScope(api.getApiUrl(), api.connectionVersion(), node);
  rememberImagePreview(preview("A"), uploaded, "data:image/png;base64,QQ==");
  rememberImagePreview(preview("B"), uploaded, "data:image/png;base64,Qg==");
  try {
    for (const [scope, node] of [[{ mission }, "A"], [moved, "B"]] as const) {
      owner = node;
      const client = createFileClient(scope);
      const [root] = await client.roots();
      expect(root.machine).toBe(node);
      const ref = splitFileReferences("See /work/src/main.ts:7")[1].target!;
      const link = parseFileTarget("./guide.md#L4")!;
      const paths = [ref.path, relativeFilePath("docs/index.md", link.path)!, image];
      const { results } = await client.call(root.id, { action: "resolve", paths });
      const files = results!.map(r => ({ ...r.matches[0], source: root.id }));
      for (const file of files.slice(0, 2)) {
        expect((await client.call(file.source, { action: "read", path: file.path })).content).toBe(node);
      }
      const expected = `data:image/png;base64,${btoa(node)}`;
      expect(await client.loadImage(uploaded, async () => [])).toBe(expected);
      expect(await client.loadImage(image, async () => [files[2]])).toBe(expected);
      expect(await client.loadImage(image, async () => [files[2]])).toBe(expected);
      expect(calls.splice(0)).toEqual([
        `resolve:src/main.ts,docs/guide.md,docs/photo.png:workspace-${node}`,
        `read:src/main.ts:workspace-${node}`, `read:docs/guide.md:workspace-${node}`,
        `download:docs/photo.png:workspace-${node}`,
      ]);
    }
  } finally { binding.mockRestore(); server.mockRestore(); }
});
