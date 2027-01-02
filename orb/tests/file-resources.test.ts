import { describe, it, expect } from "vitest";
import {
  antigravityBrainReference,
  contextReferencePath,
  parseFileTarget,
  splitFileReferences,
  relativeFilePath,
} from "../src/fileResources";
describe("file references", () => {
  it.each([
    "audit/guarantees.yaml",
    "/workspaces/mission/repo/notes.md",
    "proof.lean:42",
    "proof.lean:42:7",
    "proof.lean:42-50",
    "proof.lean#L42",
    "proof.lean#L42C3-L50C10",
    "file:///Users/thomas/.orb/project-context/ca68973cf8de2cb8952d0d457d202e044a678eddc50ccf8e7a975192d7210322/6754af9632a2745e85c293e5aac0863370d9bd3330b9938c00cadfd215227d77/verity-core/files/Context/Morpho.md",
    "A folder/Note.md",
  ])("recognizes %s", (raw) => expect(parseFileTarget(raw)).not.toBeNull());
  it.each([
    "https://example.com/file.md",
    "javascript:alert(1)",
    "file:///etc/passwd",
    "file://other-host/tmp/notes.md",
    "/srv/.../note.md",
    "/srv/…/note.md",
    "hello world",
  ])("rejects %s", (raw) => expect(parseFileTarget(raw)).toBeNull());
  it.each([
    ["docs/Überblick.md", "docs/Überblick.md"],
    ["src/routes/+page.svelte:12", "src/routes/+page.svelte"],
    ["app/blog/[slug].tsx", "app/blog/[slug].tsx"],
    ["img/logo@2x.png", "img/logo@2x.png"],
  ])("recognizes %s in prose or code", (raw, path) =>
    expect(parseFileTarget(raw)?.path).toBe(path));
  it.each([
    ["報告/売上、12月.xlsx", "報告/売上、12月.xlsx"],
    ["Q&A, part 1's notes.md", "Q&A, part 1's notes.md"],
    ["README.md#setup", "README.md"],
    ["docs/C#.md", "docs/C#.md"],
    ["./.gitignore", ".gitignore"],
    ["Makefile:7", "Makefile"],
    ["docker/Dockerfile", "docker/Dockerfile"],
  ])("opens a link to %s", (raw, path) =>
    expect(parseFileTarget(raw, true)?.path).toBe(path));
  it.each([
    "docs",
    "src/routes/",
    "#v1.2",
    "me@example.com",
    "page.html?raw=1.0",
    "tel:+1.555",
    "..",
    "https://example.com/file.md",
    "file://other-host/tmp/notes.md",
    "/srv/.../note.md",
  ])("does not treat a link to %s as a file", (raw) =>
    expect(parseFileTarget(raw, true)).toBeNull());
  it("finds accented names in prose without joining the text around a name", () => {
    const names = (text: string) =>
      splitFileReferences(text).flatMap((part) => part.target?.path ?? []);
    expect(names("Siehe docs/Überblick.md und отчёт.csv.")).toEqual([
      "docs/Überblick.md",
      "отчёт.csv",
    ]);
    expect(names("请看notes.md文件")).toEqual(["notes.md"]);
  });
  it("separates line from identity", () => {
    expect(parseFileTarget("audit/proof.lean:42:7")).toEqual({
      path: "audit/proof.lean",
      line: 42,
    });
    expect(parseFileTarget("src/main.rs:42-58")).toEqual({
      path: "src/main.rs",
      line: 42,
    });
    expect(parseFileTarget("file:///workspace/src/main.rs#L17-L44")).toEqual({
      path: "/workspace/src/main.rs",
      line: 17,
    });
  });
  it("maps materialized project-context paths back to project-relative paths", async () => {
    expect(
      contextReferencePath(
        "/Users/thomas/.orb/project-context/ca68973cf8de2cb8952d0d457d202e044a678eddc50ccf8e7a975192d7210322/6754af9632a2745e85c293e5aac0863370d9bd3330b9938c00cadfd215227d77/verity-core/files/Context/Morpho.md",
        "verity-core",
      ),
    ).toBe("Context/Morpho.md");
    expect(
      contextReferencePath(
        "/var/lib/sandboxed-node/project-context/ca68973cf8de2cb8952d0d457d202e044a678eddc50ccf8e7a975192d7210322/verity-core/files/Context/Morpho.md",
        "verity-core",
      ),
    ).toBe("Context/Morpho.md");
    expect(
      contextReferencePath(
        "/run/sandboxed-context/verity-core/Context/Morpho.md",
        "verity-core",
      ),
    ).toBe("Context/Morpho.md");
    expect(
      contextReferencePath(
        "/run/sandboxed-context/other-project/Context/Morpho.md",
        "verity-core",
      ),
    ).toBeNull();
  });
  it("resolves materialized project-context paths through createFileClient while preserving original reference keys", async () => {
    const { createFileClient } = await import("../src/fileResources");
    const calls: unknown[] = [];
    const origFetch = globalThis.fetch;
    globalThis.fetch = (async (_url: RequestInfo | URL, init?: RequestInit) => {
      const body = JSON.parse(String(init?.body ?? "{}"));
      calls.push(body);
      if (body.action === "roots") {
        return new Response(
          JSON.stringify({
            sources: [
              { id: "context", label: "Project context", available: true },
            ],
          }),
          { status: 200 },
        );
      }
      return new Response(
        JSON.stringify({
          results: (body.paths ?? []).map((p: string) => ({
            reference: p,
            matches:
              p === "Context/Morpho.md"
                ? [{ name: "Morpho.md", path: "Context/Morpho.md", kind: "file" }]
                : [],
          })),
        }),
        { status: 200 },
      );
    }) as typeof fetch;
    try {
      const client = createFileClient({ project: "verity-core" });
      await client.roots();
      const raw =
        "/Users/thomas/.orb/project-context/ca68973cf8de2cb8952d0d457d202e044a678eddc50ccf8e7a975192d7210322/6754af9632a2745e85c293e5aac0863370d9bd3330b9938c00cadfd215227d77/verity-core/files/Context/Morpho.md";
      const reply = await client.call("context", {
        action: "resolve",
        paths: [raw],
      });
      const resolveCall = (calls as { action?: string }[]).find(
        (c) => c.action === "resolve",
      );
      expect(resolveCall).toMatchObject({
        source: "context",
        action: "resolve",
        paths: ["Context/Morpho.md"],
      });
      expect(reply.results).toEqual([
        {
          reference: raw,
          matches: [
            { name: "Morpho.md", path: "Context/Morpho.md", kind: "file" },
          ],
        },
      ]);
    } finally {
      globalThis.fetch = origFetch;
    }
  });
  it("maps Antigravity brain artifact paths and rejects traversal", () => {
    expect(
      antigravityBrainReference(
        "/home/thomas/.gemini/antigravity-cli/brain/a9d747d2-e45e-4308-b5e3-a79dd02188ce/razr_bonsai_demo.mp4",
      ),
    ).toEqual({
      root: "/home/thomas/.gemini/antigravity-cli/brain/a9d747d2-e45e-4308-b5e3-a79dd02188ce",
      rel: "razr_bonsai_demo.mp4",
    });
    expect(
      antigravityBrainReference(
        "/Users/thomas/.gemini/antigravity/brain/conv-1/scratch/clip.mp4",
      ),
    ).toEqual({
      root: "/Users/thomas/.gemini/antigravity/brain/conv-1",
      rel: "scratch/clip.mp4",
    });
    expect(
      antigravityBrainReference(
        "/home/thomas/.gemini/antigravity-cli/brain/conv-1/../../antigravity-oauth-token",
      ),
    ).toBeNull();
    expect(antigravityBrainReference("/home/thomas/work/nixos/flake.nix")).toBeNull();
  });
  it("resolves local Antigravity brain file links via mounted local root without duplicates", async () => {
    const { createFileClient } = await import("../src/fileResources");
    const invokes: { cmd: string; args: Record<string, unknown> }[] = [];
    const origTauri = (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__;
    const origFetch = globalThis.fetch;
    (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__ = {
      invoke: async (cmd: string, args: Record<string, unknown>) => {
        invokes.push({ cmd, args });
        const root = String(args.root ?? "");
        const req = (args.request ?? {}) as { paths?: string[] };
        if (root.endsWith("/brain/a9d747d2-e45e-4308-b5e3-a79dd02188ce")) {
          return {
            results: (req.paths ?? []).map((p) => ({
              reference: p,
              matches:
                p === "razr_bonsai_demo.mp4"
                  ? [{ name: "razr_bonsai_demo.mp4", path: "razr_bonsai_demo.mp4", kind: "file" }]
                  : [],
            })),
          };
        }
        return {
          results: (req.paths ?? []).map((p) => ({ reference: p, matches: [] })),
        };
      },
    };
    globalThis.fetch = (async () =>
      new Response(JSON.stringify({ sources: [] }), { status: 200 })) as typeof fetch;
    try {
      const client = createFileClient({
        mission: { id: "a90cca7c-d2b3-4512-9adc-6b32f135aef8" } as never,
      });
      await client.roots();
      const wsRoot = client.mountLocalRoot("/home/thomas/work/nixos");
      const raw =
        "/home/thomas/.gemini/antigravity-cli/brain/a9d747d2-e45e-4308-b5e3-a79dd02188ce/razr_bonsai_demo.mp4";
      const reply = await client.call(wsRoot.id, {
        action: "resolve",
        paths: [raw],
      });
      const mountedBrain = client
        .currentSources()
        .find((s) => s.local && s.path?.endsWith("/brain/a9d747d2-e45e-4308-b5e3-a79dd02188ce"));
      expect(mountedBrain).toBeDefined();
      expect(reply.results).toEqual([
        {
          reference: raw,
          matches: [
            {
              name: "razr_bonsai_demo.mp4",
              path: "razr_bonsai_demo.mp4",
              kind: "file",
              source: mountedBrain!.id,
            },
          ],
        },
      ]);
      // Once mounted, resolving via the workspace root skips re-querying the brain root so there are no duplicate matches.
      const before = invokes.length;
      const second = await client.call(wsRoot.id, {
        action: "resolve",
        paths: [raw],
      });
      expect(second.results?.[0]?.matches).toEqual([]);
      expect(invokes.slice(before).every((c) => c.args.root === "/home/thomas/work/nixos")).toBe(true);
      // A fresh file client (e.g. after connectionVersion bump, mission switch, or saved-tab reload)
      // must remount the self-describing local-path source on demand instead of failing with
      // "That file is outside this mission's workspaces".
      const freshClient = createFileClient({
        mission: { id: "a90cca7c-d2b3-4512-9adc-6b32f135aef8" } as never,
      });
      await freshClient.roots();
      const freshReply = await freshClient.call(mountedBrain!.id, {
        action: "resolve",
        paths: ["razr_bonsai_demo.mp4"],
      });
      expect(freshReply.results?.[0]?.matches?.[0]?.path).toBe("razr_bonsai_demo.mp4");
      expect(
        freshClient
          .currentSources()
          .some((s) => s.id === mountedBrain!.id && s.label === "Artifacts · local"),
      ).toBe(true);
    } finally {
      (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__ = origTauri;
      globalThis.fetch = origFetch;
    }
  });
  it("never resolves paths inside web URLs", () =>
    expect(
      splitFileReferences("See https://example.com/a/file.md now").filter(
        (p) => p.target,
      ),
    ).toHaveLength(0));
  it("preserves prose byte for byte", () => {
    const text = "Read audit/guarantees.yaml and `notes.md`.";
    expect(
      splitFileReferences(text)
        .map((p) => p.text)
        .join(""),
    ).toBe(text);
  });
});

it("resolves document links without escaping the source", () => {
  expect(relativeFilePath("audit/notes.md", "../README.md")).toBe("README.md");
  expect(relativeFilePath("docs/notes.md", "C:/Users/Jane/readme.md")).toBe("C:/Users/Jane/readme.md");
  expect(relativeFilePath("docs/notes.md", "C:\\Users\\Jane\\readme.md")).toBe("C:\\Users\\Jane\\readme.md");
  expect(relativeFilePath("notes.md", "../secret.md")).toBeNull();
  expect(relativeFilePath("audit/notes.md", "/workspace/README.md")).toBe(
    "/workspace/README.md",
  );
});

describe("workspace identity across file operations", () => {
  it.each([["A", "B"], ["A", undefined], [undefined, "B"]])("rejects a change from %s to %s under the same source ID", async (initial, changed) => {
    const { createFileClient, downloadFileChunks } = await import("../src/fileResources");
    const original = globalThis.fetch;
    const revisions: unknown[] = [];
    globalThis.fetch = async (_, init) => {
      const body = JSON.parse(String(init?.body));
      if (body.action === "roots") return Response.json({
        sources: [{ id: "workspace", available: true, source_revision: initial }],
      });
      revisions.push(body.source_revision);
      return Response.json({ source_revision: body.offset ? changed : initial,
        size: 2, bytes: [42], next: body.offset + 1 });
    };
    try {
      const client = createFileClient({ project: "same" });
      await client.roots();
      await expect(downloadFileChunks(client.call, { source: "workspace", path: "same.svg" }))
        .rejects.toThrow(/workspace changed/i);
      expect(revisions).toEqual([initial, initial]);
    } finally { globalThis.fetch = original; }
  });
});

it("does not reuse cached Markdown images after the workspace behind one ID changes", async () => {
  const { createFileClient } = await import("../src/fileResources");
  const original = globalThis.fetch;
  let revision = "A";
  globalThis.fetch = async (_, init) => {
    const body = JSON.parse(String(init?.body));
    if (body.action === "roots") return Response.json({
      sources: [{ id: "workspace", available: true, source_revision: revision }],
    });
    expect(body.source_revision).toBe(revision);
    return Response.json({ source_revision: revision, size: 1, bytes: [revision.charCodeAt(0)], next: 1 });
  };
  const load = async () => {
    const client = createFileClient({ project: "cached-image" });
    return client.loadImage("hero.png", async () => {
      await client.roots();
      return [{ source: "workspace", path: "hero.png", name: "hero.png", kind: "file" }];
    }, "workspace");
  };
  try {
    expect(await load()).toContain("base64,QQ==");
    revision = "B";
    expect(await load()).toContain("base64,Qg==");
  } finally { globalThis.fetch = original; }
});

import { parseInlineAst } from "../src/markdownAst";
it.each([
  ["docs/v1.0%23draft.md", "docs/v1.0#draft.md"],
  ["README%232.md#setup", "README#2.md"],
  ["file:///tmp/v1.0%23draft.md#setup", "/tmp/v1.0#draft.md"],
  ["docs/C%23.md#setup", "docs/C#.md"],
  ["docs/C#.md#setup", "docs/C#.md"],
  ["docs/v1.0%2523draft.md", "docs/v1.0%23draft.md"],
])("resolves the Markdown file name before the heading in %s", (href, path) => {
  const node = parseInlineAst(`[file](${href})`)[0];
  expect(node.t === "file_link" && parseFileTarget(node.raw, true)?.path).toBe(path);
});

it.each(["me@example.com", "ops@k8s.io", "first.last@example.com", "me@bu\u0308cher.de", "me@host.xn--p1ai"])("keeps %s as prose", email => {
  expect(parseFileTarget(email)).toBeNull();
  expect(parseFileTarget(email, true)).toBeNull();
  expect(splitFileReferences("Ask " + email + ".").filter(p => p.target)).toHaveLength(0);
});

it.each([["%23", "#"], ["%2523", "%23"]])("decodes image paths with %s once", (encoded, literal) => {
  const node = parseInlineAst(`![img](docs/v1.0${encoded}draft.png)`)[0];
  expect(node.t === "workspace_img" && parseFileTarget(node.path, true)?.path).toBe(`docs/v1.0${literal}draft.png`);
});

it("decodes a path separately from a malformed percent in the heading", () => {
  const node = parseInlineAst("[sec](docs/my%20report.md#100%)")[0];
  expect(node.t === "file_link" && parseFileTarget(node.raw, true)?.path).toBe("docs/my report.md");
});

it("keeps the complete route filename in prose", () => {
  expect(splitFileReferences("See src/routes/+page.svelte:12").flatMap(p => p.target ?? [])).toEqual([{path: "src/routes/+page.svelte", line: 12}]);
});

it.each(["ci/cd", "/v1/users.json", "c#.net", "localhost:8080", "ratio-16:9"])("ignores a Markdown heading %s before parsing line suffixes", fragment => {
  expect(parseFileTarget("docs/api.md#" + fragment, true)).toEqual({ path: "docs/api.md" });
});

it("keeps a scale suffix on a bare image and excludes international mail", () => {
  expect(parseFileTarget("logo@2x.png", true)?.path).toBe("logo@2x.png");
  expect(parseFileTarget("me@bücher.de", true)).toBeNull();
  expect(splitFileReferences("See logo@2x.png and me@bücher.de").flatMap(p => p.target?.path ?? [])).toEqual(["logo@2x.png"]);
});

it("does not interpret an escaped colon as a line number", () => {
  const node = parseInlineAst("[file](docs/foo.md%3A12)")[0];
  expect(node.t === "file_link" && node.raw).toBe("docs/foo.md%3A12");
  expect(parseFileTarget("docs/foo.md%3A12", true)).toBeNull();
});

it.each(["img/icon.dark@2x.png", "docs/1.2.Überblick.md", "bericht.überblick.md", "app/blog/[slug].tsx", "app/[id]/+page.svelte", "logo@1.5x.avif"])("keeps %s intact in running text", path => {
  const parts = splitFileReferences("See " + path + ".");
  expect(parts.flatMap(p => p.target?.path ?? [])).toEqual([path]);
  expect(parts.map(p => p.text).join("")).toBe("See " + path + ".");
});

it.each(["EU/me@example.com", "ops@k8s.io/sec@k8s.io"])("does not link addresses in %s", text => {
  expect(splitFileReferences("Notify " + text).filter(p => p.target)).toHaveLength(0);
});

it.each(["s3://bucket/data.csv", "git@github.com:org/repo.git", "page.html?next=/a.json"])("rejects a non-file destination %s", raw => {
  expect(parseFileTarget(raw, true)).toBeNull();
});

it.each([
  ["[notes.md]", ["notes.md"]],
  ["[src/app.ts:12]", ["src/app.ts"]],
  ["[app/blog/[slug].tsx]", ["app/blog/[slug].tsx"]],
  ["foo.ts...bar.ts", ["foo.ts", "bar.ts"]],
  ["foo.ts..bar.ts", ["foo.ts", "bar.ts"]],
  ["./foo@1.2.3.tgz", ["foo@1.2.3.tgz"]],
  ["/etc/systemd/system/getty@tty1.service", ["/etc/systemd/system/getty@tty1.service"]],
])("preserves references in %s", (text, paths) => {
  expect(splitFileReferences(text).flatMap(p => p.target?.path ?? [])).toEqual(paths);
});
it.each(["//cdn.example.org/test.png", "git@github.com:org/repo.git", "s3://bucket/data.csv", "page.html?next=/a.json", "file://other-host/tmp/notes.md"])("skips %s throughout prose", raw => {
  expect(splitFileReferences("See " + raw).filter(p => p.target)).toHaveLength(0);
  expect(parseFileTarget(raw, true)).toBeNull();
});
