import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, waitFor } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import type { Mission } from "../src/api";
import {
  applyInlinePresentationPatch,
  patchPresentationRows,
  evaluateInlinePresentationPatch,
  PRESENTATION_FALLBACK_COALESCE_MS,
} from "../src/App";
import { FilePanelButton, FilePanelProvider } from "../src/FilePanel";
import {
  MdView,
  parsedMarkdownCacheStatsForTest,
  seedParsedMarkdown,
} from "../src/Markdown";
import { VirtualTurns } from "../src/VirtualTurns";
import { setScrollKeeper } from "../src/mission/scrollPolicy";
import { NativeMissionView } from "../src/mission/MissionView";
import {
  resetSideQuestionStorageForTest,
  sideQuestionKey,
} from "../src/sideQuestionStorage";

const streamMock = vi.hoisted(() => ({
  onEvent: undefined as undefined | ((ev: any) => void),
  onReady: undefined as undefined | (() => void),
  onLagged: undefined as undefined | (() => void),
  getMissionOpenBundle: vi.fn(),
}));

const apiMock = vi.hoisted(() => ({
  getMission: vi.fn(),
  seedCachedMission: vi.fn(),
  listQueuedMessages: vi.fn(),
}));

const cacheMock = vi.hoisted(() => ({
  warmLive: false,
  behindMission: false,
  refreshTranscript: vi.fn(),
}));

vi.mock("../src/stream", async () => {
  const actual = await vi.importActual<typeof import("../src/stream")>("../src/stream");
  return {
    ...actual,
    streamMission: vi.fn((_id: string | null, onEvent: (ev: any) => void, onLagged?: () => void, onReady?: () => void) => {
      streamMock.onEvent = onEvent;
      streamMock.onLagged = onLagged;
      streamMock.onReady = onReady;
      return () => {};
    }),
    getMissionOpenBundle: streamMock.getMissionOpenBundle,
  };
});

vi.mock("../src/api", async () => {
  const actual = await vi.importActual<typeof import("../src/api")>("../src/api");
  return {
    ...actual,
    getMission: apiMock.getMission,
    listQueuedMessages: apiMock.listQueuedMessages,
    seedCachedMission: (...args: unknown[]) => {
      apiMock.seedCachedMission(...args);
      return (actual.seedCachedMission as (...a: unknown[]) => void)(...args);
    },
  };
});

vi.mock("../src/missionCache", async () => {
  const actual = await vi.importActual<typeof import("../src/missionCache")>("../src/missionCache");
  return {
    ...actual,
    isMissionWarmLive: vi.fn(() => cacheMock.warmLive),
    isTranscriptBehindMission: vi.fn(() => cacheMock.behindMission),
    refreshTranscript: (...args: Parameters<typeof actual.refreshTranscript>) =>
      cacheMock.refreshTranscript(...args),
  };
});

beforeEach(() => {
  Object.defineProperty(HTMLElement.prototype, "scrollTo", {
    configurable: true,
    value: vi.fn(),
  });
  streamMock.onEvent = undefined;
  streamMock.onReady = undefined;
  streamMock.onLagged = undefined;
  streamMock.getMissionOpenBundle.mockReset();
  apiMock.getMission.mockReset();
  apiMock.seedCachedMission.mockReset();
  apiMock.listQueuedMessages.mockReset();
  apiMock.listQueuedMessages.mockResolvedValue([]);
  cacheMock.warmLive = false;
  cacheMock.behindMission = false;
  cacheMock.refreshTranscript.mockReset();
});

afterEach(() => {
  cleanup();
  resetSideQuestionStorageForTest();
  vi.unstubAllGlobals();
});

describe("1. Sidebar badge lag & presentation poll storm (App.tsx)", () => {
  const baseMission = (overrides: Partial<Mission> = {}): Mission => ({
    id: "m-inline-1",
    status: "active",
    title: "Original title",
    history: [],
    parent_mission_id: "parent-root",
    project: "orb",
    folder: "perf",
    tags: ["priority"],
    state_revision: 5,
    created_at: "2026-12-17T10:00:00Z",
    updated_at: "2026-12-17T10:05:00Z",
    metadata_updated_at: "2026-12-17T10:04:00Z",
    ...overrides,
  });

  it("applies a burst in one list pass and retains newer fields, ambiguity and missing IDs", () => {
    const rows = Array.from({length: 1000}, (_, i) => baseMission({id: String(i)}));
    const frames = Array.from({length: 401}, (_, i) => ({
      status: "active", state_revision: i + 6, metadata_updated_at: "2026-12-19T10:00:00Z", title: "title-" + i,
    }));
    const events = new Map<string, Record<string, unknown>[]>([
      ["0", [...frames, {status:"interrupted", state_revision: 3}]],
      ["1", [{status:"cancelled"}]], ["unknown", frames],
    ]);
    const missing = new Set(events.keys()), ambiguous = new Set<string>();
    const lookup = vi.spyOn(events, "get");
    const result = patchPresentationRows(rows, events, ambiguous, missing);
    expect(lookup).toHaveBeenCalledTimes(rows.length);
    expect(result[0]).toMatchObject({ title: "title-400", state_revision: 406 });
    expect(result[1]).toBe(rows[1]);
    expect(result[999]).toBe(rows[999]);
    expect([...ambiguous]).toEqual(["1"]);
    expect([...missing]).toEqual(["unknown"]);
  });

  it("coalesces legacy presentation hints without inline status at 120ms instead of 1500ms", () => {
    expect(PRESENTATION_FALLBACK_COALESCE_MS).toBe(120);
  });

  it("returns null when mission_presentation has no inline status (older Core fallback)", () => {
    const row = baseMission();
    expect(applyInlinePresentationPatch(row, { mission_id: row.id, kind: "mission_updated" })).toBeNull();
  });

  it("patches status, updated_at, title, and metadata_updated_at immediately while preserving hierarchy", () => {
    const row = baseMission();
    const next = applyInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "completed",
      updated_at: "2026-12-17T10:06:00Z",
      title: "Updated title",
      metadata_updated_at: "2026-12-17T10:06:00Z",
      status_message: "Finished",
      state_revision: 6,
    });
    expect(next).not.toBeNull();
    expect(next!.status).toBe("completed");
    expect(next!.updated_at).toBe("2026-12-17T10:06:00Z");
    expect(next!.title).toBe("Updated title");
    expect(next!.metadata_updated_at).toBe("2026-12-17T10:06:00Z");
    expect(next!.status_message).toBe("Finished");
    expect(next!.parent_mission_id).toBe("parent-root");
    expect(next!.project).toBe("orb");
    expect(next!.folder).toBe("perf");
  });

  it("never clobbers newer state with stale updated_at or stale state_revision", () => {
    const row = baseMission({
      status: "completed",
      updated_at: "2026-12-17T10:10:00Z",
      state_revision: 10,
    });
    const staleByTime = applyInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "active",
      updated_at: "2026-12-17T10:05:00Z",
    });
    expect(staleByTime).toBe(row);

    const staleByRev = applyInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "active",
      updated_at: "2026-12-17T10:11:00Z",
      state_revision: 9,
    });
    expect(staleByRev).toBe(row);
  });

  it("respects monotonic metadata_updated_at so stale or unstamped hints never overwrite confirmed title", () => {
    const row = baseMission({
      title: "Confirmed rename",
      metadata_updated_at: "2026-12-17T10:08:00Z",
      updated_at: "2026-12-17T10:08:00Z",
    });
    const next = applyInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "awaiting_user",
      updated_at: "2026-12-17T10:09:00Z",
      title: "Stale title",
      metadata_updated_at: "2026-12-17T10:04:00Z",
    });
    expect(next).not.toBeNull();
    expect(next!.status).toBe("awaiting_user");
    expect(next!.updated_at).toBe("2026-12-17T10:09:00Z");
    expect(next!.title).toBe("Confirmed rename");
    expect(next!.metadata_updated_at).toBe("2026-12-17T10:08:00Z");
  });

  it("F1: never writes unparseable updated_at and distinguishes ambiguous conflicting status from known_stale", () => {
    const row = baseMission({
      status: "completed",
      updated_at: "2026-12-17T10:10:00Z",
      state_revision: 10,
    });

    // Strictly older timestamp -> known_stale (ignored quietly)
    const knownStale = evaluateInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "active",
      updated_at: "2026-12-17T10:05:00Z",
    });
    expect(knownStale).toEqual({ kind: "known_stale" });

    // Conflicting status lacking BOTH valid updated_at and state_revision -> ambiguous (triggers HTTP fallback)
    const ambiguousUnstamped = evaluateInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "active",
    });
    expect(ambiguousUnstamped).toEqual({ kind: "ambiguous" });
    expect(applyInlinePresentationPatch(row, { mission_id: row.id, status: "active" })).toBeNull();

    // Conflicting status with unparseable updated_at and no state_revision -> ambiguous
    const ambiguousUnparseable = evaluateInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "active",
      updated_at: "not-a-date",
    });
    expect(ambiguousUnparseable).toEqual({ kind: "ambiguous" });

    // Same status with unparseable updated_at -> applied, but NEVER overwrites updated_at with garbage
    const sameStatusGarbageDate = evaluateInlinePresentationPatch(row, {
      mission_id: row.id,
      status: "completed",
      updated_at: "not-a-date",
      status_message: "Still done",
    });
    expect(sameStatusGarbageDate.kind).toBe("applied");
    if (sameStatusGarbageDate.kind === "applied") {
      expect(sameStatusGarbageDate.mission.updated_at).toBe("2026-12-17T10:10:00Z");
      expect(sameStatusGarbageDate.mission.status_message).toBe("Still done");
    }
  });
});

describe("2. Mount & post-turn HTTP storm elimination (MissionView.tsx)", () => {
  const settledItems = [
    { kind: "user" as const, key: "u1", messageId: "u1", text: "Explain the fix" },
    { kind: "text" as const, key: "a1", text: "Here is the complete answer.", live: false },
  ];

  it("paints older turns when staged hydration completes on the same stream and cursor", async () => {
    const { putTranscript, peekReadyTranscript, transcriptVersion } = await import("../src/missionCache");
    const id = "m-staged-history";
    const initial: Mission = {
      id, title: "Staged history", status: "active", history: [],
      created_at: "2026-12-17T10:00:00Z", updated_at: "2026-12-17T10:00:00Z",
    };
    const stream = [
      { type: "user_message", sequence: 1, eventId: "u0", data: { id: "u0", content: "Earlier question" } },
      { type: "assistant_message", sequence: 2, eventId: "a0", data: { content: "Earlier answer", success: true } },
      { type: "user_message", sequence: 3, eventId: "u1", data: { id: "u1", content: "Explain the fix" } },
      { type: "assistant_message", sequence: 4, eventId: "a1", data: { content: "Here is the complete answer.", success: true } },
    ];
    const preview = { stream, cursor: 4, items: settledItems, fromLog: true, detailsPending: false, stagedPending: true };
    cacheMock.warmLive = true;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue(preview);
    putTranscript(id, preview);
    const view = render(() => <NativeMissionView id={id} initial={initial} />);
    await view.findByText("Here is the complete answer.");
    expect(view.queryByText("Earlier question")).toBeNull();
    expect(peekReadyTranscript(id)?.stagedPending).toBe(true);

    const version = transcriptVersion();
    putTranscript(id, { ...preview, stagedPending: undefined, items: [
      { kind: "user", key: "u0", messageId: "u0", text: "Earlier question" },
      { kind: "text", key: "a0", text: "Earlier answer", live: false },
      ...settledItems,
    ] });
    await waitFor(() => expect(transcriptVersion()).toBeGreaterThan(version));
    expect(view.getByText("Earlier question")).toBeTruthy();
    expect(view.getByText("Earlier answer")).toBeTruthy();
    expect(view.getByText("Here is the complete answer.")).toBeTruthy();
  });

  it("skips resync(true) on live mission_status_changed when stream is healthy, warm-live, caught up, and settled; coalesces refresh(true)", async () => {
    const { putTranscript } = await import("../src/missionCache");
    const id = "m-settled-turn";
    const initial: Mission = {
      id,
      title: "Settled turn test",
      status: "active",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    putTranscript(id, {
      stream: [
        { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Explain the fix" } },
        { type: "assistant_message", sequence: 2, eventId: "a1", data: { content: "Here is the complete answer.", success: true } },
      ],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    let resolveGetMission!: (m: Mission) => void;
    apiMock.getMission.mockImplementation(
      () => new Promise<Mission>((resolve) => { resolveGetMission = resolve; }),
    );
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));

    // Mark stream healthy via onReady
    streamMock.onReady?.();
    expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(0);

    // Deliver terminal status after settled live reply
    streamMock.onEvent!({
      type: "mission_status_changed",
      data: { status: "completed" },
    });
    // A second status frame while refresh(true) is already in flight must coalesce
    streamMock.onEvent!({
      type: "status",
      data: { status: "completed" },
    });

    await Promise.resolve();
    await Promise.resolve();

    // Neither onEvent nor mission()?.status createEffect triggered resync(true)
    expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(0);
    // Coalesced to a single GET /missions/:id
    expect(apiMock.getMission).toHaveBeenCalledTimes(1);

    resolveGetMission({ ...initial, status: "completed", updated_at: "2026-12-17T10:01:00Z" });
    await Promise.resolve();
  });

  it("fires resync(true) exactly once (not twice) when mission_status_changed arrives with an unsettled reply", async () => {
    const id = "m-unsettled-turn";
    const initial: Mission = {
      id,
      title: "Unsettled turn test",
      status: "active",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue({ ...initial, status: "completed" });
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [
        { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Hello" } },
        { type: "assistant_message", sequence: 2, eventId: "a1", data: { content: "Recovered", success: true } },
      ],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));
    expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(0);
    streamMock.onReady?.();

    // Only a user message exists — no settled assistant reply yet
    streamMock.onEvent!({
      type: "user_message",
      data: { id: "u-live", content: "Still waiting" },
    });
    streamMock.onEvent!({
      type: "mission_status_changed",
      data: { status: "completed" },
    });

    await waitFor(() => expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(1));
    // Verify no second resync from mission()?.status createEffect
    await new Promise((r) => setTimeout(r, 20));
    expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(1);
  });

  it("defers mount refresh() until mount resync(true) finishes so /open-seeded metadata avoids parallel duplicate getMission", async () => {
    const id = "m-cold-mount";
    const initial: Mission = {
      id,
      title: "Cold mount",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    let resolveResync!: (snap: any) => void;
    cacheMock.warmLive = false;
    cacheMock.refreshTranscript.mockImplementation(
      () => new Promise((resolve) => { resolveResync = resolve; }),
    );
    apiMock.getMission.mockResolvedValue(initial);

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(1));

    // While resync(true) (/open) is still in flight, getMission must NOT have been fired in parallel
    expect(apiMock.getMission).toHaveBeenCalledTimes(0);

    resolveResync({
      stream: [
        { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Hi" } },
        { type: "assistant_message", sequence: 2, eventId: "a1", data: { content: "Done", success: true } },
      ],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    await waitFor(() => expect(apiMock.getMission).toHaveBeenCalledTimes(1));
  });

  it("F2: never skips resync(true) on failed/cancelled/interrupted status or client-placed missions", async () => {
    const { putTranscript } = await import("../src/missionCache");
    for (const scenario of [
      { id: "m-f2-failed", placementKind: undefined, nextStatus: "failed" },
      { id: "m-f2-cancelled", placementKind: undefined, nextStatus: "cancelled" },
      { id: "m-f2-client", placementKind: "client", nextStatus: "completed" },
    ]) {
      cleanup();
      streamMock.onEvent = undefined;
      streamMock.onReady = undefined;
      cacheMock.refreshTranscript.mockReset();
      apiMock.getMission.mockReset();
      const initial: Mission = {
        id: scenario.id,
        title: `F2 ${scenario.id}`,
        status: "active",
        ...(scenario.placementKind ? { placement_kind: scenario.placementKind } : {}),
        history: [],
        created_at: "2026-12-17T10:00:00Z",
        updated_at: "2026-12-17T10:00:00Z",
      };
      cacheMock.warmLive = true;
      cacheMock.behindMission = false;
      putTranscript(scenario.id, {
        stream: [
          { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Run" } },
          { type: "assistant_message", sequence: 2, eventId: "a1", data: { content: "Partial", success: true } },
        ],
        items: settledItems,
        cursor: 2,
        fromLog: true,
        hasOlder: false,
        spineComplete: true,
      });
      apiMock.getMission.mockResolvedValue({ ...initial, status: scenario.nextStatus });
      cacheMock.refreshTranscript.mockResolvedValue({
        stream: [],
        items: settledItems,
        cursor: 2,
        fromLog: true,
        hasOlder: false,
        spineComplete: true,
      });

      render(() => <NativeMissionView id={scenario.id} initial={initial} />);
      await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));
      streamMock.onReady?.();

      streamMock.onEvent!({
        type: "mission_status_changed",
        data: { status: scenario.nextStatus },
      });

      await waitFor(() => expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(1));
    }
  });

  it("F3: consumes handledStreamStatus one-shot so a later generic status -> refresh(true) returning failed still triggers resync(true)", async () => {
    const { putTranscript } = await import("../src/missionCache");
    const id = "m-f3-one-shot";
    const initial: Mission = {
      id,
      title: "F3 one-shot",
      status: "active",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    putTranscript(id, {
      stream: [
        { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Run" } },
        { type: "assistant_message", sequence: 2, eventId: "a1", data: { content: "Done", success: true } },
      ],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });
    apiMock.getMission
      .mockResolvedValueOnce({ ...initial, status: "completed", updated_at: "2026-12-17T10:01:00Z" })
      .mockResolvedValueOnce({ ...initial, status: "failed", updated_at: "2026-12-17T10:02:00Z" });
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(streamMock.onEvent).toBeTypeOf("function"));
    streamMock.onReady?.();

    // First transition: settled completed -> no resync(true)
    streamMock.onEvent!({
      type: "mission_status_changed",
      data: { status: "completed" },
    });
    await waitFor(() => expect(apiMock.getMission).toHaveBeenCalledTimes(1));
    expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(0);

    // Later generic `status` event -> triggers refresh(true) returning `failed`
    streamMock.onEvent!({ type: "status", data: {} });
    await waitFor(() => expect(apiMock.getMission).toHaveBeenCalledTimes(2));
    // Must NOT be suppressed by the earlier completed transition
    await waitFor(() => expect(cacheMock.refreshTranscript).toHaveBeenCalledTimes(1));
  });

  it("F4: registers a lightweight side-panel stub before lazy SideQuestions mounts so the /btw toolbar button stays visible", async () => {
    const id = "m-f4-side-stub";
    const initial: Mission = {
      id,
      title: "F4 side stub",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    const view = render(() => (
      <FilePanelProvider scope={{ mission: initial }} missionOpen={id}>
        <FilePanelButton />
        <NativeMissionView id={id} initial={initial} />
      </FilePanelProvider>
    ));

    // Toolbar button for `/btw` must be present immediately even while SideQuestions is lazy/unmounted
    const btwBtn = await waitFor(() => {
      const btn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Side question"]');
      expect(btn).not.toBeNull();
      return btn!;
    });
    expect(btwBtn.getAttribute("aria-expanded")).toBe("false");
  });

  it("F4a: clicking Side question button mounts SideQuestions without flickering closed and focuses /btw", async () => {
    const id = "m-f4a-click-btw";
    const initial: Mission = {
      id,
      title: "F4a click btw",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    const view = render(() => (
      <FilePanelProvider scope={{ mission: initial }} missionOpen={id}>
        <FilePanelButton />
        <NativeMissionView id={id} initial={initial} />
      </FilePanelProvider>
    ));

    const btwBtn = await waitFor(() => {
      const btn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Side question"]');
      expect(btn).not.toBeNull();
      return btn!;
    });
    expect(btwBtn.getAttribute("aria-expanded")).toBe("false");

    const expandedAfterClick: Array<string | null> = [];
    const observer = new MutationObserver(() => {
      expandedAfterClick.push(btwBtn.getAttribute("aria-expanded"));
    });
    observer.observe(btwBtn, { attributes: true, attributeFilter: ["aria-expanded"] });

    try {
      fireEvent.click(btwBtn);
      expect(btwBtn.getAttribute("aria-expanded")).toBe("true");

      const sideTextarea = await waitFor(() => {
        const ta = view.container.querySelector<HTMLTextAreaElement>(
          'aside[aria-label="Side question panel"] .btw-sidebar-content textarea',
        );
        expect(ta).not.toBeNull();
        return ta!;
      });

      await waitFor(() => {
        expect(btwBtn.getAttribute("aria-expanded")).toBe("true");
        expect(document.activeElement).toBe(sideTextarea);
      });

      const sideAside = view.container.querySelector<HTMLElement>('aside[aria-label="Side question panel"]');
      expect(sideAside?.style.display).not.toBe("none");
      expect(expandedAfterClick).not.toContain("false");
    } finally {
      observer.disconnect();
    }
  });

  it("F4b: opening /btw via composer while Files panel is open closes Files and opens /btw", async () => {
    const id = "m-f4b-files-open-btw";
    const initial: Mission = {
      id,
      title: "F4b files open",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    const view = render(() => (
      <FilePanelProvider scope={{ mission: initial }} missionOpen={id}>
        <FilePanelButton />
        <NativeMissionView id={id} initial={initial} />
      </FilePanelProvider>
    ));

    const filesBtn = await waitFor(() => {
      const btn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Files"]');
      expect(btn).not.toBeNull();
      return btn!;
    });
    fireEvent.click(filesBtn);
    await waitFor(() => {
      expect(filesBtn.getAttribute("aria-expanded")).toBe("true");
      expect(view.container.querySelector('aside[aria-label="Files"]')).not.toBeNull();
    });

    // Submit `/btw` in the main composer to invoke `openSideQuestions` while SideQuestions is unmounted
    const mainTextarea = await waitFor(() => {
      const ta = view.container.querySelector<HTMLTextAreaElement>(".dock textarea");
      expect(ta).not.toBeNull();
      return ta!;
    });
    mainTextarea.value = "/btw";
    fireEvent.input(mainTextarea, { target: { value: "/btw" } });
    fireEvent.keyDown(mainTextarea, { key: "Enter" });

    const sideTextarea = await waitFor(() => {
      const ta = view.container.querySelector<HTMLTextAreaElement>(
        'aside[aria-label="Side question panel"] .btw-sidebar-content textarea',
      );
      expect(ta).not.toBeNull();
      return ta!;
    });

    await waitFor(() => {
      expect(filesBtn.getAttribute("aria-expanded")).toBe("false");
      expect(view.container.querySelector('aside[aria-label="Files"]')).toBeNull();
      const btwBtn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Side question"]');
      expect(btwBtn?.getAttribute("aria-expanded")).toBe("true");
      expect(document.activeElement).toBe(sideTextarea);
    });
  });

  it("F4c: readSideQuestion persisted open state auto-mounts SideQuestions", async () => {
    const id = "m-f4c-persisted-open";
    const key = sideQuestionKey(id);
    resetSideQuestionStorageForTest();
    localStorage.setItem(
      key,
      JSON.stringify({
        history: [{ question: "Persisted question", answer: "Persisted side answer" }],
        draft: "",
        model: "",
        open: true,
        docked: false,
      }),
    );

    const initial: Mission = {
      id,
      title: "F4c persisted open",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    try {
      const view = render(() => (
        <FilePanelProvider scope={{ mission: initial }} missionOpen={id}>
          <FilePanelButton />
          <NativeMissionView id={id} initial={initial} />
        </FilePanelProvider>
      ));

      await waitFor(() => {
        const content = view.container.querySelector<HTMLElement>(
          'aside[aria-label="Side question panel"] .btw-sidebar-content',
        );
        expect(content?.querySelector("textarea")).not.toBeNull();
        expect(content?.textContent).toContain("Persisted side answer");
      });

      const btwBtn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Side question"]');
      expect(btwBtn?.getAttribute("aria-expanded")).toBe("true");
    } finally {
      localStorage.removeItem(key);
    }
  });

  it("F4d: switching from a mission with /btw open to a sibling mission with unmounted SideQuestions hides /btw and restores it on return", async () => {
    const missionA: Mission = {
      id: "m-f4d-open-a",
      title: "Mission A",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };
    const missionB: Mission = {
      id: "m-f4d-closed-b",
      title: "Mission B",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockImplementation(async (id: string) => (id === missionA.id ? missionA : missionB));
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    const [activeId, setActiveId] = createSignal(missionA.id);
    const view = render(() => (
      <FilePanelProvider
        scope={{ mission: activeId() === missionA.id ? missionA : missionB }}
        missionOpen={activeId()}
      >
        <FilePanelButton />
        <NativeMissionView id={missionA.id} initial={missionA} active={activeId() === missionA.id} />
        <NativeMissionView id={missionB.id} initial={missionB} active={activeId() === missionB.id} />
      </FilePanelProvider>
    ));

    const btwBtn = await waitFor(() => {
      const btn = view.container.querySelector<HTMLButtonElement>('button[aria-label="Side question"]');
      expect(btn).not.toBeNull();
      return btn!;
    });

    // Open /btw on Mission A
    fireEvent.click(btwBtn);
    await waitFor(() => {
      expect(btwBtn.getAttribute("aria-expanded")).toBe("true");
      expect(
        view.container.querySelector('aside[aria-label="Side question panel"] .btw-sidebar-content textarea'),
      ).not.toBeNull();
    });

    // Switch to sibling Mission B (where SideQuestions is unmounted and /btw is closed)
    setActiveId(missionB.id);
    await waitFor(() => {
      expect(btwBtn.getAttribute("aria-expanded")).toBe("false");
    });

    // Switch back to Mission A: /btw restores automatically
    setActiveId(missionA.id);
    await waitFor(() => {
      expect(btwBtn.getAttribute("aria-expanded")).toBe("true");
    });
  });

  it("F5: keeps RemoteQueue eagerly mounted on idle remote missions so cross-client queue reconciliation still polls", async () => {
    const id = "m-f5-remote-queue";
    const initial: Mission = {
      id,
      title: "F5 remote queue",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = true;
    cacheMock.behindMission = false;
    apiMock.getMission.mockResolvedValue(initial);
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [],
      items: settledItems,
      cursor: 2,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
    });

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(apiMock.listQueuedMessages).toHaveBeenCalled());
  });

  it("F6: deferred mount refresh() completing successfully never clears a transcript answerIncomplete error", async () => {
    const id = "m-f6-transcript-error";
    const initial: Mission = {
      id,
      title: "F6 transcript error",
      status: "completed",
      history: [],
      created_at: "2026-12-17T10:00:00Z",
      updated_at: "2026-12-17T10:00:00Z",
    };

    cacheMock.warmLive = false;
    cacheMock.behindMission = false;
    cacheMock.refreshTranscript.mockResolvedValue({
      stream: [
        { type: "user_message", sequence: 1, eventId: "u1", data: { id: "u1", content: "Original question" } },
      ],
      items: [{ kind: "user" as const, key: "u1", messageId: "u1", text: "Original question" }],
      cursor: 1,
      fromLog: true,
      hasOlder: false,
      spineComplete: true,
      answerIncomplete: true,
    });
    apiMock.getMission.mockResolvedValue(initial);

    render(() => <NativeMissionView id={id} initial={initial} />);
    await waitFor(() => expect(apiMock.getMission).toHaveBeenCalledTimes(1));
    // Even after deferred refresh() succeeded, the transcript error must remain visible
    await waitFor(() =>
      expect(document.body.textContent).toContain("The final answer is still missing"),
    );
  });
});

describe("3. Streaming Markdown global LRU thrash fix (Markdown.tsx)", () => {
  it("does not insert intermediate streaming prefixes into parsedMessages or evict cached static ASTs", () => {
    const staticDoc = "## Preserved cached document\n\nThis AST must survive streaming.";
    seedParsedMarkdown(staticDoc, [{ t: "p", raw: staticDoc, text: staticDoc, hydrated: true }]);
    const beforeStats = parsedMarkdownCacheStatsForTest();
    expect(beforeStats.has(staticDoc)).toBe(true);

    const [text, setText] = createSignal("Stream start");
    const view = render(() => <MdView text={text()} />);

    const sizeAfterMount = parsedMarkdownCacheStatsForTest().size;
    const intermediates: string[] = [];
    let acc = "Stream start";
    for (let i = 1; i <= 400; i++) {
      acc += ` word${i}`;
      intermediates.push(acc);
      setText(acc);
    }

    const afterStats = parsedMarkdownCacheStatsForTest();
    // No intermediate prefixes inserted once sawMultipleTexts became true
    expect(afterStats.size).toBe(sizeAfterMount);
    expect(afterStats.has(staticDoc)).toBe(true);
    expect(afterStats.has(intermediates[0])).toBe(false);
    expect(afterStats.has(intermediates[199])).toBe(false);
    expect(afterStats.has(intermediates[399])).toBe(false);
    // Final streamed text is still rendered via incrementalMarkdown()
    expect(view.container.textContent).toContain("word400");
  });
});

describe("4. Bottom-anchor stability on prepend (VirtualTurns.tsx)", () => {
  type Row = { key: string; text: string };

  it("keeps atBottom pinned via scrollKeeper with zero jump when older spine rows prepend", async () => {
    const initial: Row[] = Array.from({ length: 12 }, (_, i) => ({
      key: `tail-${i}`,
      text: `Tail turn ${i}`,
    }));
    const [items, setItems] = createSignal<Row[]>(initial);
    let scrollerEl!: HTMLDivElement;
    const settle = vi.fn(() => {
      scrollerEl.scrollTop = scrollerEl.scrollHeight - scrollerEl.clientHeight;
    });

    render(() => (
      <div class="scroll" ref={(el) => { scrollerEl = el; }}>
        <VirtualTurns
          items={items()}
          text={(row) => row.text}
          estimate={() => 100}
          initialBottom
        >
          {(row) => <div>{row.text}</div>}
        </VirtualTurns>
      </div>
    ));

    Object.defineProperty(scrollerEl, "clientHeight", { configurable: true, value: 400 });
    Object.defineProperty(scrollerEl, "scrollHeight", { configurable: true, value: 1200 });
    scrollerEl.scrollTop = 800;
    setScrollKeeper(scrollerEl, { settle, pinned: () => true, markIntent: () => {} });

    settle.mockClear();

    // Simulate older spine rows prepending above the initial viewport
    const older: Row[] = Array.from({ length: 10 }, (_, i) => ({
      key: `older-${i}`,
      text: `Older turn ${i}`,
    }));
    Object.defineProperty(scrollerEl, "scrollHeight", { configurable: true, value: 2200 });
    setItems([...older, ...initial]);

    await Promise.resolve();
    await Promise.resolve();

    expect(settle).toHaveBeenCalled();
    expect(scrollerEl.scrollTop).toBe(1800);
  });

  it("shifts scrollTop by prepend delta when reader is unpinned (scrolled up)", async () => {
    const initial: Row[] = Array.from({ length: 12 }, (_, i) => ({
      key: `u-tail-${i}`,
      text: `Tail turn ${i}`,
    }));
    const [items, setItems] = createSignal<Row[]>(initial);
    let scrollerEl!: HTMLDivElement;
    const settle = vi.fn();

    render(() => (
      <div class="scroll" ref={(el) => { scrollerEl = el; }}>
        <VirtualTurns
          items={items()}
          text={(row) => row.text}
          estimate={() => 100}
        >
          {(row) => <div>{row.text}</div>}
        </VirtualTurns>
      </div>
    ));

    Object.defineProperty(scrollerEl, "clientHeight", { configurable: true, value: 400 });
    Object.defineProperty(scrollerEl, "scrollHeight", { configurable: true, value: 1200 });
    scrollerEl.scrollTop = 200;
    setScrollKeeper(scrollerEl, { settle, pinned: () => false, markIntent: () => {} });

    const older: Row[] = Array.from({ length: 5 }, (_, i) => ({
      key: `u-older-${i}`,
      text: `Older turn ${i}`,
    }));
    Object.defineProperty(scrollerEl, "scrollHeight", { configurable: true, value: 1700 });
    setItems([...older, ...initial]);

    await Promise.resolve();
    await Promise.resolve();

    // 5 prepended rows * 100px estimate = 500px delta -> 200 + 500 = 700
    expect(scrollerEl.scrollTop).toBe(700);
  });
});
