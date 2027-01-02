import { peekReadyTranscript, putTranscript, type TranscriptSnap } from "./missionCache";
import type { StreamEvent } from "./stream";
import { applyStreamEvents, buildTranscript, reuseUnchanged, type StreamItem } from "./transcriptModel";
import { queuedUserEvents, withOptimisticUsers } from "./transcriptLattice";

const STREAMED_THOUGHT_BACKENDS = new Set(["claudecode", "claude", "pi"]);

/** Core marks the pieces of a thought it stored as separate rows. Rows cached before it did, or read
 * from an older Core, carry no mark. */
export function markThoughtPieces(stream: StreamEvent[], backend: unknown): StreamEvent[] {
  const unmarked = (e: StreamEvent) => e.type === "thinking" && !e.data.thought_id && !e.data.fragment;
  if (!STREAMED_THOUGHT_BACKENDS.has(String(backend ?? "").toLowerCase()) || !stream.some(unmarked)) return stream;
  return stream.map(e => unmarked(e) ? { ...e, data: { ...e.data, fragment: true } } : e);
}

/** Join the unmarked pieces of a cached transcript. `current` comes back as is when there were none. */
export function joinCachedThoughts(id: string, backend: unknown, current: StreamItem[]): StreamItem[] {
  const snap = peekReadyTranscript(id);
  const stream = snap && markThoughtPieces(snap.stream, backend);
  if (!snap || !stream || stream === snap.stream) return current;
  const items = withOptimisticUsers(buildTranscript([...stream, ...(snap.liveTail ?? [])], id), snap.items, id);
  const next: TranscriptSnap = { ...snap, stream, items, settledItems: undefined, settledSeq: undefined, openTailEvents: undefined };
  const joined = putTranscript(id, next)?.items ?? items;
  return reuseUnchanged(current, applyStreamEvents(joined, queuedUserEvents(current)));
}
