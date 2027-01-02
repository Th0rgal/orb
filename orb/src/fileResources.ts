import { nativeInvoke } from "./native";
import { missionNode } from "./machines/nodes";
import { imagePreview, imagePreviewScope, loadImagePreview } from "./imagePreviews";
import {
  api,
  getApiUrl,
  listProjectFiles,
  readProjectFile,
  getJwt,
  connectionVersion,
  isClientPlacement,
  type Mission,
} from "./api";
import { localBinding } from "./localAgents";
import { imageByteLimit, imageMime } from "./imageTypes";
export interface FileScope {
  mission?: Mission | null;
  project?: string;
}
export interface FileSource {
  source_revision?: string;
  id: string;
  label: string;
  path?: string;
  machine?: string;
  available: boolean;
  legacy?: boolean;
  local?: boolean;
  /** Another attempt of a replacement chain on the same machine (read-only). */
  group?: "earlier" | "later";
  mission?: string;
}
export interface FileEntry {
  name: string;
  path: string;
  kind: string;
  size?: number;
  modified?: number;
}
export interface FileRef extends FileEntry {
  source: string;
  line?: number;
}
export interface FileRead {
  content: string | null;
  binary: boolean;
  size: number;
  truncated: boolean;
  modified?: number;
}
export interface FileReply {
  source_revision?: string;
  sources?: FileSource[];
  entries?: FileEntry[];
  results?: { reference: string; matches: (FileEntry & { source?: string })[] }[];
  content?: string | null;
  binary?: boolean;
  size?: number;
  truncated?: boolean;
  bytes?: number[];
  next?: number;
}
export interface FileOp {
  action: string;
  path?: string;
  query?: string;
  paths?: string[];
  offset?: number;
}
export const fileScopeKey = (s: FileScope) =>
  `${getApiUrl()}:${s.mission?.id ?? `project:${s.project ?? ""}`}${s.mission?.machine_transfer ? `:transfer:${s.mission.machine_transfer.id}` : ""}`;
export function createFileClient(scope: FileScope) {
  const project = scope.mission?.project ?? scope.project;
  const endpoint = getApiUrl(), version = connectionVersion(), token = getJwt();
  const mission = scope.mission;
  const transfer = mission?.machine_transfer?.destination;
  const destination = transfer ? (transfer.kind === "client" ? "local" : transfer.kind === "core" ? "core" : transfer.id)
    : isClientPlacement(mission) || (mission && localBinding(mission.id)) ? "local"
    : missionNode(mission) ?? "core";
  const previewScope = imagePreviewScope(endpoint, version, destination);
  const binding = scope.mission && (!scope.mission.machine_transfer || scope.mission.machine_transfer.destination.kind === "client") ? localBinding(scope.mission.id) : undefined;
  // A transfer can reuse the same source ID and path. Keep the first binding
  // for the lifetime of this client, including concurrent reads and root retries.
  const revisions = new Map<string, string | undefined>();
  function pin(source: string, revision?: string) {
    if ((revision !== undefined && (typeof revision !== "string" || !revision.trim())) ||
        (revisions.has(source) && revisions.get(source) !== revision))
      throw new Error("Workspace changed. Reopen this mission before reading files.");
    revisions.set(source, revision);
  }
  const server = async (source: string, op: FileOp) => {
    if (version !== connectionVersion()) throw new Error("Connection changed");
    const reply = await api<FileReply>("/api/file-resources", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        mission_id: scope.mission?.id,
        project,
        source,
        ...op,
        source_revision: revisions.get(source),
      }),
    });
    if (version !== connectionVersion()) throw new Error("Connection changed");
    if (source) pin(source, reply.source_revision);
    else for (const root of reply.sources ?? []) if (root.available) pin(root.id, root.source_revision);
    return reply;
  };
  let sources: FileSource[] = [];
  const customLocalRoots: FileSource[] = [];
  const artifacts = new Map<string, string>();
  function mountLocalRoot(dir: string, labelOverride?: string): FileSource {
    const norm = dir.replace(/\/+$/, "") || "/";
    const existing = [...sources, ...customLocalRoots].find(
      (s) => s.local && s.path?.replace(/\/+$/, "") === norm,
    );
    if (existing) return existing;
    const label = norm.split("/").filter(Boolean).at(-1) ?? norm;
    const root: FileSource = {
      id: `local-path/${encodeURIComponent(norm)}`,
      label: labelOverride ?? `${label} · local`,
      path: norm,
      available: true,
      local: true,
    };
    customLocalRoots.push(root);
    if (!sources.some((s) => s.id === root.id)) sources = [root, ...sources];
    return root;
  }

  async function roots() {
    const eventsPromise = scope.mission
      ? api<unknown>(
          `/api/control/missions/${scope.mission.id}/events?limit=4000&types=assistant_message&include_counts=false&exclude_content=true`,
          undefined,
          undefined,
          "p2",
        ).catch(() => null)
      : Promise.resolve(null);
    try {
      sources = ((await server("", { action: "roots" })).sources ?? []).filter(source => source.id !== "controller");
    } catch (e) {
      // Only a missing route enables compatibility. Auth/network errors remain errors.
      if (!(e instanceof Error) || !/404|405/.test(e.message)) throw e;
      sources = project
        ? [
            {
              id: "context",
              label: "Project context · current",
              available: true,
              legacy: true,
            },
          ]
        : [];
      if (scope.mission && !binding)
        sources.unshift({
          id: "unavailable",
          label: "Workspace · backend update required",
          available: false,
        });
    }
    if (binding)
      sources.unshift({
        id: "local",
        label: "Workspace · this computer",
        path: binding.cwd,
        available: true,
        local: true,
      });
    const rows = await eventsPromise;
    if (rows) {
      try {
        const events = Array.isArray(rows)
          ? rows
          : ((rows as { events?: unknown[] }).events ?? []);
        for (const row of events as {
          metadata?: {
            shared_files?: { name?: string; path?: string; url: string }[];
          };
        }[])
          for (const file of row.metadata?.shared_files ?? []) {
            const url = new URL(file.url, getApiUrl());
            if (
              url.origin !== new URL(getApiUrl()).origin ||
              url.pathname !== "/api/fs/download"
            )
              continue;
            const name =
              file.name ??
              file.path?.split("/").at(-1) ??
              url.searchParams.get("path")?.split("/").at(-1) ??
              "artifact";
            artifacts.set(name, url.toString());
          }
        if (artifacts.size)
          sources.push({
            id: "artifacts",
            label: "Published artifacts",
            available: true,
          });
      } catch {
        /* Artifacts unavailable; workspace reads remain available. */
      }
    }
    for (const root of customLocalRoots) {
      if (!sources.some((s) => s.id === root.id)) sources.unshift(root);
    }
    return sources;
  }
  async function call(source: string, op: FileOp): Promise<FileReply> {
    let root = sources.find((s) => s.id === source);
    if (!root && source.startsWith("local-path/")) {
      try {
        const dir = decodeURIComponent(source.slice("local-path/".length));
        if ((dir.startsWith("/") || /^[a-z]:[/\\]/i.test(dir)) && nativeInvoke()) {
          root = mountLocalRoot(
            dir,
            antigravityBrainReference(`${dir}/_`) ? "Artifacts · local" : undefined,
          );
        }
      } catch {
        /* malformed source id stays unavailable */
      }
    }
    if (!root?.available) throw new Error(unavailableReason(source, root));
    if (source === "artifacts") {
      const entries: FileEntry[] = [...artifacts.keys()].map((name) => ({
        name, path: name, kind: "file",
      }));
      if (op.action === "list") return { entries };
      if (op.action === "search")
        return {
          entries: entries.filter((e) =>
            e.name.toLowerCase().includes((op.query ?? "").toLowerCase()),
          ),
        };
      if (op.action === "resolve")
        return {
          results: (op.paths ?? []).map((reference) => ({
            reference,
            matches: entries.filter((e) => e.path === reference),
          })),
        };
      if (!entries.some((e) => e.path === op.path))
        throw new Error("File unavailable");
      const response = await fetch(artifacts.get(op.path!)!, {
        headers: { Authorization: `Bearer ${getJwt() ?? ""}` },
      });
      if (!response.ok) throw new Error("Artifact unavailable");
      const bytes = new Uint8Array(await response.arrayBuffer());
      const offset = op.offset ?? 0,
        part = bytes.slice(offset, offset + 1024 * 1024);
      if (op.action === "download")
        return {
          bytes: [...part],
          size: bytes.length,
          next: offset + part.length,
        };
      return {
        content: part.includes(0) ? null : new TextDecoder().decode(part),
        binary: part.includes(0),
        truncated: bytes.length > part.length,
        size: bytes.length,
      };
    }
    if (op.action === "resolve" && op.paths?.length) {
      const original = op.paths;
      const mapped = original.map((reference) =>
        source === "context" && project
          ? (contextReferencePath(reference, project) ?? reference)
          : root.path
            ? stripRootPrefix(reference, root.path)
            : reference,
      );
      if (root.local) {
        const invoke = nativeInvoke();
        const localRoot = root.path ?? binding?.cwd;
        if (!invoke || !localRoot)
          throw new Error(
            "Open this mission on the computer that started it",
          );
        const brainEntries: { index: number; root: string; rel: string }[] = [];
        const mainIndices: number[] = [];
        const mainPaths: string[] = [];
        const allowBrainFallback =
          source === "local" ||
          !sources.some((s) => s.id === "local" && s.available);
        for (let i = 0; i < original.length; i++) {
          const brain = allowBrainFallback
            ? antigravityBrainReference(original[i])
            : null;
          if (
            brain &&
            !sources.some(
              (s) => s.local && s.path?.replace(/\/+$/, "") === brain.root,
            )
          ) {
            brainEntries.push({ index: i, ...brain });
          } else {
            mainIndices.push(i);
            mainPaths.push(mapped[i]);
          }
        }
        const results: {
          reference: string;
          matches: (FileEntry & { source?: string })[];
        }[] = original.map((reference) => ({ reference, matches: [] }));
        const tasks: Promise<void>[] = [];
        if (mainPaths.length) {
          tasks.push(
            invoke<FileReply>("browse_local_files", {
              root: localRoot,
              request: {
                path: "",
                query: "",
                offset: 0,
                ...op,
                paths: mainPaths,
              },
            }).then((reply) => {
              (reply.results ?? []).forEach((row, idx) => {
                const origIdx = mainIndices[idx];
                if (origIdx !== undefined) {
                  results[origIdx] = {
                    reference: original[origIdx],
                    matches: row.matches ?? [],
                  };
                }
              });
            }),
          );
        }
        if (brainEntries.length) {
          const byBrainRoot = new Map<
            string,
            { index: number; rel: string }[]
          >();
          for (const entry of brainEntries) {
            const list = byBrainRoot.get(entry.root) ?? [];
            list.push({ index: entry.index, rel: entry.rel });
            byBrainRoot.set(entry.root, list);
          }
          for (const [brainDir, items] of byBrainRoot) {
            tasks.push(
              invoke<FileReply>("browse_local_files", {
                root: brainDir,
                request: {
                  path: "",
                  query: "",
                  offset: 0,
                  ...op,
                  paths: items.map((it) => it.rel),
                },
              })
                .then((reply) => {
                  let mounted: FileSource | undefined;
                  (reply.results ?? []).forEach((row, idx) => {
                    const item = items[idx];
                    if (!item || !row.matches?.length) return;
                    mounted ??= mountLocalRoot(brainDir, "Artifacts · local");
                    results[item.index] = {
                      reference: original[item.index],
                      matches: row.matches.map((m) => ({
                        ...m,
                        source: mounted!.id,
                      })),
                    };
                  });
                })
                .catch(() => {
                  /* missing or ungranted brain folder never fails workspace resolution */
                }),
            );
          }
        }
        await Promise.all(tasks);
        return { results };
      }
      const reply = await (root.legacy && project
          ? (async () => ({
              results: await Promise.all(
                mapped.map(async (reference) => {
                  try {
                    const slash = reference.lastIndexOf("/");
                    const entries =
                      (
                        await call(source, {
                          action: "list",
                          path: slash < 0 ? "" : reference.slice(0, slash),
                        })
                      ).entries ?? [];
                    return {
                      reference,
                      matches: entries.filter(
                        (e) => e.kind === "file" && e.path === reference,
                      ),
                    };
                  } catch {
                    return { reference, matches: [] };
                  }
                }),
              ),
            }))()
          : server(source, { ...op, paths: mapped }));
      return {
        ...reply,
        results: (reply.results ?? []).map((row, index) => ({
          ...row,
          reference: original[index] ?? row.reference,
        })),
      };
    }
    if (root.local) {
      const invoke = nativeInvoke();
      const localRoot = root.path ?? binding?.cwd;
      if (!invoke || !localRoot)
        throw new Error("Open this mission on the computer that started it");
      return invoke<FileReply>("browse_local_files", {
        root: localRoot,
        request: { path: "", query: "", paths: [], offset: 0, ...op },
      });
    }
    if (root.legacy && project) {
      if (op.action === "list")
        return {
          entries: (await listProjectFiles(project, op.path ?? "")).map(
            (e) => ({
              ...e,
              path: [op.path, e.name].filter(Boolean).join("/"),
              modified: undefined,
            }),
          ),
        };
      if (op.action === "read") {
        const content = await readProjectFile(project, op.path ?? "");
        return {
          content,
          binary: false,
          truncated: false,
          size: new TextEncoder().encode(content).length,
        };
      }
      throw new Error(
        "Update the backend to search or download workspace files",
      );
    }
    return server(source, op);
  }
  async function loadUploadedImage(path: string): Promise<string | null> {
    // The initial Core upload predates the mission and lives in context/, outside
    // its workspace root. Use the upload API's authenticated, path-checked reader.
    // Never reinterpret a node/local path as a Core path.
    if (version !== connectionVersion() || destination !== "core" || !mission) return null;
    const mime = imageMime(path);
    if (!mime) return null;
    const limit = imageByteLimit(mime);
    const queries: URLSearchParams[] = [];
    if (mission.workspace_id) queries.push(new URLSearchParams({path, workspace_id:mission.workspace_id, mission_id:mission.id}));
    queries.push(new URLSearchParams({path}));
    for (const query of queries) {
      const response = await fetch(`${endpoint}/api/fs/download?${query}`, {
        headers: {Authorization:`Bearer ${token ?? ""}`}, signal:AbortSignal.timeout(15000),
      });
      if (version !== connectionVersion()) return null;
      if (!response.ok) {
        // A workspace-bound path can be outside that root yet be a valid Core
        // upload. Both candidates are independently checked by the server.
        if ([400,403,404].includes(response.status)) continue;
        throw new Error("Couldn’t load the image. Click to retry.");
      }
      const reader = response.body?.getReader();
      if (!reader) return null;
      const chunks: Uint8Array[] = [];
      let size = 0;
      try {
        while (true) {
          const {value,done} = await reader.read();
          if (done) break;
          size += value.byteLength;
          if (version !== connectionVersion() || size > limit) { await reader.cancel(); return null; }
          chunks.push(value);
        }
      } finally { reader.releaseLock(); }
      if (!size || version !== connectionVersion()) return null;
      return URL.createObjectURL(new Blob(chunks as BlobPart[], {type: mime}));
    }
    return null;
  }
  async function loadImage(path: string, resolve: () => Promise<FileRef[]>, documentSource?: string): Promise<string | null> {
    if (version !== connectionVersion()) return null;
    const uploaded = documentSource === undefined && imagePreview(previewScope, path);
    if (uploaded) return uploaded;
    const mime = imageMime(path);
    if (!mime) return null;
    // Recent active files expire even if status metadata has not changed.
    const revision = [mission?.updated_at, Math.floor(Date.now() / 300000)];
    const refs = await resolve();
    if (version !== connectionVersion()) return null;
    const first = refs[0];
    const scopeKey = JSON.stringify([previewScope, fileScopeKey(scope), revision, documentSource,
      first && [first.source, first.path, revisions.get(first.source)]]);
    const result = await loadImagePreview(scopeKey, path, async () => {
      if (!refs.length) {
        if (documentSource !== undefined) return null;
        const url = await loadUploadedImage(path);
        if (!url) return null;
        try { return await (await fetch(url)).blob(); }
        finally { URL.revokeObjectURL(url); }
      }
      const ref = refs[0], chunks: Uint8Array[] = [];
      let offset = 0;
      const limit = imageByteLimit(mime);
      while (true) {
        const part = await call(ref.source, { action: "download", path: ref.path, offset });
        if (version !== connectionVersion() || !part.bytes?.length || !part.size || part.size > limit) return null;
        offset += part.bytes.length;
        if (offset > limit) return null;
        chunks.push(new Uint8Array(part.bytes));
        if (offset >= part.size) break;
      }
      return new Blob(chunks as BlobPart[], { type: mime });
    });
    return version === connectionVersion() ? result : null;
  }
  return { roots, currentSources: () => [...sources], call, mountLocalRoot, loadUploadedImage, loadImage, imagePreview: (path: string) => version === connectionVersion() ? imagePreview(previewScope, path) : undefined };
}
/** Largest file a transcript link downloads: the chunks are held in memory until saved. */
export const LINK_DOWNLOAD_LIMIT = 512 * 1024 * 1024;
// Keep transfer and progress handling off the startup path.
const downloads = () => import("./fileDownloads");
export const downloadFileBlob: typeof import("./fileDownloads").downloadFileBlob =
  async (...args) => (await downloads()).downloadFileBlob(...args);
export const downloadFileChunks: typeof import("./fileDownloads").downloadFileChunks =
  async (...args) => (await downloads()).downloadFileChunks(...args);
/** Why a source cannot be read, in the user's terms. */
export function unavailableReason(id: string, root?: FileSource): string {
  if (/^(earlier|later):/.test(id))
    return root
      ? `The session's workspace on ${root.machine ?? "its machine"} can't be reached`
      : "That session is no longer linked to this mission";
  if (root?.machine) return `${root.machine} is offline or unreachable`;
  if (id === "unavailable") return "Update the backend to browse this workspace";
  return root
    ? `${root.label.split(" · ")[0]} isn't available yet`
    : "That file is outside this mission's workspaces";
}
function stripRootPrefix(reference: string, rootPath: string): string {
  const normRoot = rootPath.replace(/\/+$/, "");
  if (normRoot && reference.startsWith(normRoot + "/"))
    return reference.slice(normRoot.length + 1);
  return reference;
}
/** Map local Antigravity brain artifact paths (`~/.gemini/antigravity(-cli)/brain/<id>/<rel>`) to their root + relative path. */
export function antigravityBrainReference(
  raw: string,
): { root: string; rel: string } | null {
  const clean = raw.replace(/\\/g, "/");
  const m =
    /^(\/(?:[^/]+\/)*\.gemini\/antigravity(?:-cli)?\/brain\/[^/]+)\/(.+)$/.exec(
      clean,
    );
  if (!m || !m[2] || m[2].split("/").includes("..")) return null;
  return { root: m[1], rel: m[2] };
}
/** Map materialized project-context replica paths (local, node, or container) back to project-relative paths. */
export function contextReferencePath(
  raw: string,
  project: string,
): string | null {
  const clean = raw.replace(/\\/g, "/");
  for (const pattern of [
    /(?:^|\/)\.orb\/project-context\/[0-9a-f]{64}\/[0-9a-f]{64}\/([^/]+)\/files\/(.+)$/i,
    /(?:^|\/)project-context\/[0-9a-f]{64}\/([^/]+)\/files\/(.+)$/i,
    /(?:^|\/)\.sandboxed-sh\/project-files\/([^/]+)\/(.+)$/,
    /^\/run\/sandboxed-context\/([^/]+)\/(.+)$/,
  ]) {
    const m = pattern.exec(clean);
    if (m && m[1] === project && m[2] && !m[2].split("/").includes(".."))
      return m[2];
  }
  return null;
}
import { fileLinkTarget, normalizeMarkdownFileUrl } from "./markdownAst";
/** File URLs go through Orb's scoped file resolver, never webview navigation. */
export const normalizeFileUrl = normalizeMarkdownFileUrl;
const FILE_NAME = /(?:^|\/)[\p{L}\p{M}\p{N}_. ()+@~$[\]-]+\.[a-zA-Z0-9_-]{1,12}$/u;
/** What a link may name: any name with an extension, a dotfile, or a file known without one. */
const LINKED_FILE_NAME =
  /(?:^|\/)(?:[^/<>|"*?:\\]+\.[a-zA-Z0-9_-]{1,12}|\.[a-zA-Z0-9][\w.-]*|(?:GNU)?[Mm]akefile|[Jj]ustfile|Dockerfile|Containerfile|Gemfile|Rakefile|Procfile|Vagrantfile|Jenkinsfile|Brewfile|Caddyfile|LICEN[SC]E|COPYING|NOTICE|README|CHANGELOG|AUTHORS|CODEOWNERS|VERSION|lean-toolchain)$/;
/** `link`: the text is a link's target, not a candidate found in prose or code. */
export function parseFileTarget(
  raw: string,
  link = false,
): { path: string; line?: number } | null {
  let path = raw.trim();
  const suffix = path.match(
    /(?::(\d+)(?:-\d+|:\d+(?:-\d+)?)?|#L(\d+)(?:C\d+)?(?:-L?\d+(?:C\d+)?)?)$/,
  );
  const line = suffix ? Number(suffix[1] ?? suffix[2]) : undefined;
  if (suffix) path = path.slice(0, -suffix[0].length);
  // Split a literal heading before decoding escaped hashes or percent signs.
  // C#.md is a filename, so keep the hash unless its prefix names a file.
  if (link && path.includes("#")) {
    const file = path.replace(/#[^/#]*$/, "");
    if (LINKED_FILE_NAME.test(fileLinkTarget(file))) path = file;
  }
  path = link && /%2[35]/i.test(path) ? fileLinkTarget(path) : normalizeFileUrl(path);
  if (
    !path ||
    /^(https?:|mailto:|javascript:|data:|file:)/i.test(path) ||
    path.includes("…") ||
    path.includes("...") ||
    /[\n\r\0]/.test(path)
  )
    return null;
  const name = link ? LINKED_FILE_NAME : FILE_NAME;
  if (link) {
    // An anchor in the same document or a bare mail address is not a file.
    if (/^#|^[^/\s]+@[a-z-]+(?:\.[a-z-]+)+$/i.test(path)) return null;
  }
  if (!name.test(path) || /[<>|]/.test(path)) return null;
  return { path: path.replace(/^\.\//, ""), line };
}
/** Only inline prose candidates. Markdown code blocks are handled by the renderer. */
export function splitFileReferences(
  text: string,
): { text: string; target?: ReturnType<typeof parseFileTarget> }[] {
  // Scripts written without spaces stay out, or the sentence around a name would join it.
  const re =
    /(?:\/?(?:[\w\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}\p{M}.@~-]+\/)+)?[\w\p{Script=Latin}\p{Script=Greek}\p{Script=Cyrillic}\p{M}@~-]+(?:\.[\w-]+)+(?:#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?|:\d+(?:-\d+|:\d+(?:-\d+)?)?)?/gu;
  const urls = [...text.matchAll(/(?:https?:\/\/|mailto:)\S+/g)].map((m) => [
    m.index!,
    m.index! + m[0].length,
  ]);
  const out: { text: string; target?: ReturnType<typeof parseFileTarget> }[] =
    [];
  let offset = 0;
  for (const m of text.matchAll(re)) {
    const start = m.index!;
    const before = text.slice(Math.max(0, start - 10), start);
    if (urls.some(([from, to]) => start >= from && start < to)) continue;
    if (
      /(?:https?:\/\/|mailto:|\w:\/\/)[^\s]*$/.test(before) ||
      text[start - 1] === "@"
    )
      continue;
    if (start > offset) out.push({ text: text.slice(offset, start) });
    out.push({ text: m[0], target: parseFileTarget(m[0]) });
    offset = start + m[0].length;
  }
  if (offset < text.length) out.push({ text: text.slice(offset) });
  return out;
}

/** Resolve document links relative to their file, without escaping the source. */
export function relativeFilePath(
  document: string,
  target: string,
): string | null {
  if (target.startsWith("/") || /^[a-z]:[/\\]/i.test(target)) return target;
  const parts = document.split("/").slice(0, -1);
  for (const part of target.split("/")) {
    if (!part || part === ".") continue;
    if (part === "..") {
      if (!parts.length) return null;
      parts.pop();
    } else parts.push(part);
  }
  return parts.join("/");
}
