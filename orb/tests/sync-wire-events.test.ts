import { afterEach, expect, it, vi } from "vitest";
import fixtures from "../../shared/orb-spec/fixtures/sync-wire-events.json";
import { checkInitialPage } from "../src/answerRecovery";
import { clearConnection, setConnection } from "../src/api";
import { peekTranscript } from "../src/missionCache";
import { cacheReset } from "../src/pageCache";
import { setMultiplexSyncEnabledForTest, streamMission, type StoredEvent, type StreamEvent } from "../src/stream";

afterEach(() => {
  setMultiplexSyncEnabledForTest(false);
  clearConnection();
  cacheReset();
  vi.unstubAllGlobals();
});

it.each(fixtures.cases)("reconciles Core sync and stored rows for $name", async ({ name, frame, stored }) => {
  let socket: { onmessage?: (event: { data: string }) => void } | undefined;
  vi.stubGlobal("WebSocket", class {
    readyState = 1;
    onopen?: () => void;
    onmessage?: (event: { data: string }) => void;
    constructor() { socket = this; queueMicrotask(() => this.onopen?.()); }
    send() {}
    close() { this.readyState = 3; }
  });
  setConnection("http://sync-wire.test", "jwt-sync");
  setMultiplexSyncEnabledForTest(true);
  const inbox = frame.type === "inbox_answer_push";
  const received: StreamEvent[] = [];
  const stop = streamMission(inbox ? "other" : frame.mission_id, event => received.push(event), () => {});
  try {
    await vi.waitFor(() => expect(socket?.onmessage).toBeTypeOf("function"));
    socket!.onmessage!({ data: JSON.stringify(frame) });
    const row = inbox ? peekTranscript(frame.mission_id)!.stream[0] : received[0];
    expect(received).toHaveLength(inbox ? 0 : 1);
    expect(row.storedId).toBeUndefined();
    expect(row.eventId ?? null).toBe(stored.event_id);
    expect(row).toMatchObject({
      type: "assistant_message", sequence: stored.sequence,
      data: { canonical: stored.event_type === "assistant_message_canonical", content: stored.content },
    });
    if (name === "inbox") expect(row.data).toMatchObject(stored.metadata);
    if (name === "top-level-preview") expect(row.data).toMatchObject({ partial: true, inbox_preview: true });

    // The malformed fixtures exercise both guards independently. Neither a
    // cold stored page nor a live preview can launder the invalid evidence.
    const malformed = name === "conflicting-copies" || name === "nested-preview";
    const verdict = (event: StoredEvent, stream: StreamEvent[]) => checkInitialPage(
      "account", stored.mission_id, { protocol: 1, events: [event] }, undefined, { stream });
    const wire = stored as unknown as StoredEvent;
    expect(verdict(wire, [])).toBe(malformed ? "conflict" : "accept");
    expect(verdict(wire, [row])).toBe(malformed ? "conflict" : "accept");
    if (malformed) {
      const { id, event_id, mission_id, sequence, timestamp, event_type, content } = stored;
      expect(verdict({ id, event_id, mission_id, sequence, timestamp, event_type, content }, [row])).toBe("conflict");
    }
    if (stored.event_id !== null) expect(verdict({ ...wire, event_id: null }, [row])).toBe("conflict");
  } finally { stop(); }
});
