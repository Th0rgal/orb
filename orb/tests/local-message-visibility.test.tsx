import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { render, waitFor } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import type { Mission } from "../src/api";
import type { QueuedLocalMessage } from "../src/localMessageQueue";

const queueHooks = vi.hoisted(() => ({
  getQueued: (_mission: string) => [] as QueuedLocalMessage[],
  getAccepted: (_mission: string) => [] as QueuedLocalMessage[],
  forgetAccepted: (_ids: Set<string>) => {},
}));

const streamState = vi.hoisted(() => ({
  event: undefined as undefined | ((event: any) => void),
}));

vi.mock("../src/stream", async () => ({
  ...(await vi.importActual("../src/stream")),
  streamMission: (_id: string, receive: (event: any) => void) => {
    streamState.event = receive;
    return () => {};
  },
}));

vi.mock("../src/api", async () => ({
  ...(await vi.importActual("../src/api")),
  getMission: vi.fn(async (id: string) => ({
    id,
    status: "awaiting_user",
    placement_kind: "client",
    backend: "antigravity",
    history: [],
    created_at: "",
    updated_at: "",
  })),
}));

vi.mock("../src/localMessageQueue", async () => {
  const actual = await vi.importActual<typeof import("../src/localMessageQueue")>("../src/localMessageQueue");
  return {
    ...actual,
    queuedLocalMessages: (mission: string) => queueHooks.getQueued(mission),
    acceptedLocalMessages: (mission: string) => queueHooks.getAccepted(mission),
    forgetAcceptedLocalMessages: (ids: Set<string>) => queueHooks.forgetAccepted(ids),
  };
});

import { NativeMissionView } from "../src/mission/MissionView";

const makeRow = (id: string, mission: string, text: string, state: QueuedLocalMessage["state"] = "accepted"): QueuedLocalMessage => ({
  id: id as ReturnType<typeof crypto.randomUUID>,
  mission,
  text,
  state,
  waiting: false,
  request: {
    id: mission,
    harness: "antigravity",
    bin: "agy",
    cwd: "/tmp/work",
    prompt: text,
  },
});

describe("local follow-up visibility across accepted handoff and repeated prompts", () => {
  beforeEach(() => {
    Object.defineProperty(HTMLElement.prototype, "scrollTo", { configurable: true, value: vi.fn() });
    streamState.event = undefined;
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("keeps an accepted local user message visible until canonical user_message arrives", async () => {
    const missionId = "978f2884-724b-47f0-ab04-5737044ac584";
    const msgId = "a78c0416-c144-4ed3-9efd-4cfaa6eca863";
    const [queued, setQueued] = createSignal<QueuedLocalMessage[]>([]);
    const [accepted, setAccepted] = createSignal<QueuedLocalMessage[]>([]);
    const forgot: string[] = [];
    queueHooks.getQueued = (m) => queued().filter((r) => r.mission === m);
    queueHooks.getAccepted = (m) => accepted().filter((r) => r.mission === m);
    queueHooks.forgetAccepted = (ids) => {
      for (const id of ids) if (id) forgot.push(id);
      setAccepted((rows) => (rows.some((r) => ids.has(r.id)) ? rows.filter((r) => !ids.has(r.id)) : rows));
    };

    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string | URL) => {
        const s = String(url);
        if (s.includes("since=")) {
          return Response.json([], { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Max-Sequence": "47" } });
        }
        return Response.json(
          [
            { id: 46, event_id: "u46", sequence: 46, event_type: "user_message", content: "earlier question", timestamp: "2026-12-03T18:01:59Z" },
            { id: 47, event_id: "a47", sequence: 47, event_type: "assistant_message", content: "earlier answer", timestamp: "2026-12-03T18:18:37Z" },
          ],
          { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Max-Sequence": "47", "X-Page-Max-Sequence": "47", "X-Next-Cursor": "47" } },
        );
      }),
    );

    const mission: Mission = {
      id: missionId,
      status: "awaiting_user",
      placement_kind: "client",
      backend: "antigravity",
      history: [],
      created_at: "2026-12-02T16:55:31Z",
      updated_at: "2026-12-03T18:18:37Z",
    };

    const view = render(() => <NativeMissionView id={missionId} initial={mission} />);
    await waitFor(() => expect(view.container.textContent).toContain("earlier answer"));

    // Move the message into acceptedLocalMessages (post-turn handoff before Core delivers user_message).
    setAccepted([makeRow(msgId, missionId, "but did it patch the kernel or the driver?")]);

    await waitFor(() =>
      expect(view.container.textContent).toContain("but did it patch the kernel or the driver?"),
    );
    // Must NOT have been self-evicted before canonical user_message arrived.
    expect(accepted().map((r) => r.id)).toEqual([msgId]);
    expect(forgot).not.toContain(msgId);

    // Once Core delivers the canonical user_message, acceptedLocalMessages is retired cleanly.
    streamState.event?.({
      type: "user_message",
      sequence: 48,
      eventId: msgId,
      data: { id: msgId, content: "but did it patch the kernel or the driver?", at: "2026-12-03T18:33:30Z" },
    });

    await waitFor(() => expect(accepted()).toEqual([]));
    expect(view.container.textContent).toContain("but did it patch the kernel or the driver?");
    setQueued([]);
    view.unmount();
  });

  it("does not hide a repeated short follow-up prompt after a completed assistant reply", async () => {
    const missionId = "repeat-prompt-mission";
    const msgId = "22222222-2222-4222-8222-222222222222";
    const [queued, setQueued] = createSignal<QueuedLocalMessage[]>([]);
    const [accepted] = createSignal<QueuedLocalMessage[]>([]);
    queueHooks.getQueued = (m) => queued().filter((r) => r.mission === m);
    queueHooks.getAccepted = (m) => accepted().filter((r) => r.mission === m);
    queueHooks.forgetAccepted = () => {};

    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string | URL) => {
        const s = String(url);
        if (s.includes("since=")) {
          return Response.json([], { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Max-Sequence": "2" } });
        }
        return Response.json(
          [
            { id: 1, event_id: "u1", sequence: 1, event_type: "user_message", content: "continue", timestamp: "2026-12-03T18:00:00Z" },
            { id: 2, event_id: "a1", sequence: 2, event_type: "assistant_message", content: "First step done.", timestamp: "2026-12-03T18:01:00Z" },
          ],
          { headers: { "X-Orb-Events-Protocol": "1", "X-Has-More": "false", "X-Max-Sequence": "2", "X-Page-Max-Sequence": "2", "X-Next-Cursor": "2" } },
        );
      }),
    );

    const mission: Mission = {
      id: missionId,
      status: "awaiting_user",
      placement_kind: "client",
      backend: "antigravity",
      history: [],
      created_at: "2026-12-03T18:00:00Z",
      updated_at: "2026-12-03T18:01:00Z",
    };

    const view = render(() => <NativeMissionView id={missionId} initial={mission} />);
    await waitFor(() => expect(view.container.textContent).toContain("First step done."));

    setQueued([makeRow(msgId, missionId, "continue", "dispatching")]);

    await waitFor(() => {
      const userBubbles = [...view.container.querySelectorAll(".user")];
      expect(userBubbles.length).toBe(2);
    });
    view.unmount();
  });
});
