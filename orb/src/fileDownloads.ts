import type { FileOp, FileReply } from "./fileResources";

/** Fetch a whole file through `download`, 1 MiB at a time (Core relays each chunk from the
 * node or VM that keeps the workspace). Chunks stay binary: the file is never one JSON string. */
export async function downloadFileBlob(...args: Parameters<typeof downloadFileChunks>): Promise<Blob> {
  return new Blob((await downloadFileChunks(...args)) as BlobPart[]);
}
export async function downloadFileChunks(
  call: (source: string, op: FileOp) => Promise<FileReply>,
  ref: { source: string; path: string },
  options: { signal?: AbortSignal; limit?: number; tooBig?: string; onProgress?: (received: number, total: number) => void } = {},
): Promise<Uint8Array[]> {
  const chunks: Uint8Array[] = [];
  let offset = 0, total = 1;
  while (offset < total) {
    options.signal?.throwIfAborted();
    const part = await call(ref.source, { action: "download", path: ref.path, offset });
    options.signal?.throwIfAborted();
    if (part.size === undefined) throw new Error("Incomplete file download");
    if (options.limit !== undefined && part.size > options.limit)
      throw new Error(options.tooBig ?? `File is too big to download here (${Math.ceil(part.size / 1048576)} MB, limit ${Math.round(options.limit / 1048576)} MB)`);
    total = part.size;
    if (total === 0) break;
    if (!part.bytes?.length || part.next !== offset + part.bytes.length) throw new Error("Incomplete file download");
    chunks.push(new Uint8Array(part.bytes));
    offset = part.next;
    options.onProgress?.(offset, total);
  }
  return chunks;
}

export async function previewBytes(
  call: Parameters<typeof downloadFileChunks>[0],
  ref: Parameters<typeof downloadFileChunks>[1],
  signal: AbortSignal,
): Promise<Uint8Array> {
  const chunks = await downloadFileChunks(call, ref, {
    signal,
    limit: 50 * 1024 * 1024,
    tooBig: "File preview is limited to 50 MB. Open the full file externally.",
  });
  const bytes = new Uint8Array(chunks.reduce((n, chunk) => n + chunk.length, 0));
  let position = 0;
  for (const chunk of chunks) { bytes.set(chunk, position); position += chunk.length; }
  return bytes;
}

export async function readUploadedImage(response: Response, mime: string, limit: number, current: () => boolean): Promise<string | null> {
  const reader = response.body?.getReader();
  if (!reader) return null;
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const {value,done} = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (!current() || size > limit) { await reader.cancel(); return null; }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  if (!size || !current()) return null;
  return URL.createObjectURL(new Blob(chunks as BlobPart[], {type: mime}));
}

export async function readWorkspaceImage(
  call: Parameters<typeof downloadFileChunks>[0],
  ref: Parameters<typeof downloadFileChunks>[1],
  mime: string,
  limit: number,
  current: () => boolean,
): Promise<Blob | null> {
  const chunks: Uint8Array[] = [];
  let offset = 0;
  if (!current()) return null;
  while (true) {
    const part = await call(ref.source, { action: "download", path: ref.path, offset });
    if (!current() || !part.bytes?.length || !part.size || part.size > limit) return null;
    offset += part.bytes.length;
    if (offset > limit) return null;
    chunks.push(new Uint8Array(part.bytes));
    if (offset >= part.size) break;
  }
  return new Blob(chunks as BlobPart[], { type: mime });
}
