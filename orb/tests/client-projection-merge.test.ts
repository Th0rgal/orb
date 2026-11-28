import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { render } from "@solidjs/testing-library";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  filterQueuedAgainstTranscript,
  isTerminalOrStoppedStatus,
  mergeConfirmedTitle,
  parseMetadataUpdatedAt,
  settleBlocksForStatus,
  shouldDisconnectOn401,
  type AuthErrorSource,
  type TranscriptBlock,
} from "../src/clientProjectionMerge";
import { api, clearConnection, getJwt, isConnected, setConnection, type Mission } from "../src/api";
import { rememberCoreState } from "../src/localOrigins";
import { mergeMission, resetMissionHierarchy } from "../src/missionHierarchy";
import { withLiveExecution } from "../src/nativeChromeBridge";
import { QueuedMessages } from "../src/QueuedMessages";
import { buildTranscript, settleTranscriptForStoppedMission } from "../src/transcriptModel";

interface MergeConfirmedTitleFixture {
  name: string;
  curTitle: string;
  curUpdatedAt: number | null;
  incomingTitle: string;
  incomingUpdatedAt: number | null;
  expectedTitle: string;
  expectedUpdatedAt: number | null;
}

interface FilterQueuedFixture {
  name: string;
  queuedIds: string[];
  transcriptIds: string[];
  expected: string[];
}

interface SettleBlocksFixture {
  name: string;
  missionStatus: string;
  blocks: TranscriptBlock[];
  expected: TranscriptBlock[];
}

interface Disconnect401Fixture {
  name: string;
  source: AuthErrorSource;
  coreSessionConfirmedExpired: boolean;
  expected: boolean;
}

interface ClientProjectionMergeFixtures {
  version: number;
  specModule: string;
  mergeConfirmedTitle: MergeConfirmedTitleFixture[];
  filterQueuedAgainstTranscript: FilterQueuedFixture[];
  settleBlocksForStatus: SettleBlocksFixture[];
  shouldDisconnectOn401: Disconnect401Fixture[];
}

const fixturePath = join(
  dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
  "shared",
  "orb-spec",
  "client_projection_merge_fixtures.json",
);
const fixtures = JSON.parse(readFileSync(fixturePath, "utf8")) as ClientProjectionMergeFixtures;

describe("shared/orb-spec/client_projection_merge_fixtures.json (OrbClient.Spec C6)", () => {
  it("matches every mergeConfirmedTitle fixture case", () => {
    expect(fixtures.mergeConfirmedTitle.length).toBeGreaterThanOrEqual(6);
    for (const c of fixtures.mergeConfirmedTitle) {
      const actual = mergeConfirmedTitle(
        c.curTitle,
        c.curUpdatedAt,
        c.incomingTitle,
        c.incomingUpdatedAt,
      );
      expect(actual, c.name).toEqual({
        title: c.expectedTitle,
        updatedAt: c.expectedUpdatedAt,
      });
    }
  });

  it("matches every filterQueuedAgainstTranscript fixture case and guarantees disjointness", () => {
    expect(fixtures.filterQueuedAgainstTranscript.length).toBeGreaterThanOrEqual(5);
    for (const c of fixtures.filterQueuedAgainstTranscript) {
      const actual = filterQueuedAgainstTranscript(c.queuedIds, c.transcriptIds);
      expect(actual, c.name).toEqual(c.expected);
      const transcriptSet = new Set(c.transcriptIds);
      for (const id of actual) {
        expect(transcriptSet.has(id), `${c.name}: ${id} leaked from transcript`).toBe(false);
      }
    }
  });

  it("matches every settleBlocksForStatus fixture case and closes all blocks on terminal/stopped status", () => {
    expect(fixtures.settleBlocksForStatus.length).toBeGreaterThanOrEqual(8);
    for (const c of fixtures.settleBlocksForStatus) {
      const actual = settleBlocksForStatus(c.missionStatus, c.blocks);
      expect(actual, c.name).toEqual(c.expected);
      expect(actual.length, c.name).toBe(c.blocks.length);
      if (isTerminalOrStoppedStatus(c.missionStatus)) {
        for (const block of actual) {
          expect(block.isOpen, `${c.name}: block ${block.id} stayed open`).toBe(false);
        }
      }
    }
  });

  it("matches every shouldDisconnectOn401 fixture case", () => {
    expect(fixtures.shouldDisconnectOn401.length).toBe(4);
    for (const c of fixtures.shouldDisconnectOn401) {
      expect(
        shouldDisconnectOn401(c.source, c.coreSessionConfirmedExpired),
        c.name,
      ).toBe(c.expected);
    }
  });
});

describe("orb/src integration with proved C6 client projection contracts", () => {
  beforeEach(() => {
    resetMissionHierarchy();
  });

  afterEach(() => {
    delete (window as unknown as { __TAURI_INTERNALS__?: unknown }).__TAURI_INTERNALS__;
    clearConnection();
    vi.unstubAllGlobals();
  });

  it("localOrigins.rememberCoreState never overwrites a stamped title with an unstamped or older Core response", async () => {
    setConnection("http://core.test", "token");
    const confirmations: Array<{ id: string; status?: string; title?: string; observed_at: number }> = [];
    const invoke = vi.fn(async (command: string, args: { confirmations?: typeof confirmations }) => {
      if (command === "local_origin_confirm" && args.confirmations) {
        confirmations.push(...args.confirmations);
      }
      return null;
    });
    (window as unknown as { __TAURI_INTERNALS__?: { invoke: typeof invoke } }).__TAURI_INTERNALS__ = { invoke };

    const local: Mission = {
      id: "m-1",
      title: "Final title",
      metadata_updated_at: "2026-11-18T08:00:00Z",
      status: "awaiting_user",
      local_sync_pending: false,
    };

    // Unstamped stale Core response with same status: ignored completely.
    await rememberCoreState(
      [local],
      [{ id: "m-1", title: "Draft title", status: "awaiting_user" }],
      1000,
    );
    expect(confirmations).toEqual([]);

    // Older stamped Core response with status change: keeps status update, preserves confirmed title.
    await rememberCoreState(
      [local],
      [{ id: "m-1", title: "Draft title", metadata_updated_at: "2026-11-18T07:00:00Z", status: "acknowledged" }],
      2000,
    );
    expect(confirmations).toEqual([
      { id: "m-1", status: "acknowledged", title: "Final title", observed_at: 2000 },
    ]);

    // Newer stamped Core response: updates title cleanly.
    await rememberCoreState(
      [local],
      [{ id: "m-1", title: "Renamed again", metadata_updated_at: "2026-11-18T09:00:00Z", status: "awaiting_user" }],
      3000,
    );
    expect(confirmations[1]).toEqual({
      id: "m-1",
      status: "awaiting_user",
      title: "Renamed again",
      observed_at: 3000,
    });
  });

  it("missionHierarchy.mergeMission matches mergeConfirmedTitle on stamped vs unstamped/older titles", () => {
    const confirmed = mergeMission(undefined, {
      id: "m-hier",
      title: "Final title",
      metadata_updated_at: "2026-11-18T08:00:00Z",
    });

    for (const staleStamp of [undefined, "2026-11-18T07:00:00Z"]) {
      const expected = mergeConfirmedTitle(
        confirmed.title ?? "",
        parseMetadataUpdatedAt(confirmed.metadata_updated_at),
        "Draft title",
        parseMetadataUpdatedAt(staleStamp),
      );
      const actual = mergeMission(confirmed, {
        id: "m-hier",
        title: "Draft title",
        metadata_updated_at: staleStamp,
      });
      expect(actual.title).toBe(expected.title);
      expect(parseMetadataUpdatedAt(actual.metadata_updated_at)).toBe(expected.updatedAt);
    }
  });

  it("buildTranscript and settleTranscriptForStoppedMission close open thinking and tool blocks on terminal status (matching settleBlocksForStatus)", () => {
    const onStatusEvent = buildTranscript([
      { type: "thinking", data: { content: "Checking state..." } },
      { type: "tool_call", data: { tool_call_id: "tc-1", name: "bash", args: { command: "ls" } } },
      { type: "mission_status_changed", data: { status: "interrupted" } },
    ]);

    const eventBlocks: TranscriptBlock[] = onStatusEvent
      .filter((it) => it.kind === "think" || it.kind === "tool")
      .map((it) => ({
        id: it.key,
        kind: it.kind === "think" ? "thinking" : "tool",
        isOpen: !it.done,
      }));
    expect(eventBlocks.length).toBe(2);
    expect(eventBlocks).toEqual(settleBlocksForStatus("interrupted", eventBlocks));
    for (const block of eventBlocks) {
      expect(block.isOpen).toBe(false);
    }

    const unsettled = buildTranscript([
      { type: "thinking", data: { content: "Still thinking..." } },
      { type: "tool_call", data: { tool_call_id: "tc-2", name: "bash", args: { command: "pwd" } } },
    ]);
    const settled = settleTranscriptForStoppedMission(unsettled);
    const settledBlocks: TranscriptBlock[] = settled
      .filter((it) => it.kind === "think" || it.kind === "tool")
      .map((it) => ({
        id: it.key,
        kind: it.kind === "think" ? "thinking" : "tool",
        isOpen: !it.done,
      }));
    expect(settledBlocks.length).toBe(2);
    expect(settledBlocks).toEqual(settleBlocksForStatus("stopped", settledBlocks));
    for (const block of settledBlocks) {
      expect(block.isOpen).toBe(false);
    }
  });

  it("api() follows shouldDisconnectOn401: upstream provider 401 never disconnects when Core session is valid", async () => {
    setConnection("http://core.test", "member-token");
    const fetcher = vi.fn(async (url: string) =>
      url.endsWith("/api/auth/me")
        ? Response.json({ id: "user-1" }, { status: 200 })
        : new Response("Upstream provider 401", { status: 401 }),
    );
    vi.stubGlobal("fetch", fetcher);

    await expect(api("/api/providers/antigravity-models")).rejects.toThrow("Upstream provider 401");
    expect(shouldDisconnectOn401("upstreamProvider", false)).toBe(false);
    expect(isConnected()).toBe(true);
    expect(getJwt()).toBe("member-token");

    // When /api/auth/me fails with 500 (Core expiry unconfirmed), stay connected.
    vi.stubGlobal("fetch", vi.fn(async (url: string) =>
      url.endsWith("/api/auth/me")
        ? new Response("Temporary backend error", { status: 500 })
        : new Response("Upstream provider 401", { status: 401 }),
    ));
    await expect(api("/api/providers/antigravity-models")).rejects.toThrow("Upstream provider 401");
    expect(shouldDisconnectOn401("coreSession", false)).toBe(false);
    expect(isConnected()).toBe(true);

    // When /api/auth/me itself returns 401, Core session expiry is confirmed and disconnects.
    vi.stubGlobal("fetch", vi.fn(async () => new Response("Session expired", { status: 401 })));
    await expect(api("/api/auth/me")).rejects.toThrow(/401/);
    expect(shouldDisconnectOn401("coreSession", true)).toBe(true);
    expect(isConnected()).toBe(false);
  });

  it("buildTranscript closes open blocks on all terminal/stopped statuses including stopped, timed_out, error, errored, succeeded", () => {
    for (const status of ["stopped", "timed_out", "error", "errored", "succeeded"] as const) {
      const items = buildTranscript([
        { type: "thinking", data: { content: `Thinking before ${status}` } },
        { type: "tool_call", data: { tool_call_id: `tc-${status}`, name: "bash", args: { command: "echo ok" } } },
        { type: "text_delta", data: { content: "Partial live output", mode: "delta" } },
        { type: "mission_status_changed", data: { status } },
      ]);
      const think = items.find((it) => it.kind === "think");
      const tool = items.find((it) => it.kind === "tool");
      const text = items.find((it) => it.kind === "text");
      expect(think?.kind === "think" && think.done, `${status}: thinking must be closed`).toBe(true);
      expect(tool?.kind === "tool" && tool.done, `${status}: tool must be closed`).toBe(true);
      expect(text?.kind === "text" && !text.live, `${status}: live text must be closed`).toBe(true);
    }

    // Live statuses must leave open tool and thinking blocks untouched.
    const liveItems = buildTranscript([
      { type: "tool_call", data: { tool_call_id: "tc-live", name: "bash", args: { command: "sleep 1" } } },
      { type: "thinking", data: { content: "Still working" } },
      { type: "mission_status_changed", data: { status: "active" } },
    ]);
    const liveThink = liveItems.find((it) => it.kind === "think");
    const liveTool = liveItems.find((it) => it.kind === "tool");
    expect(liveThink?.kind === "think" && liveThink.done).toBe(false);
    expect(liveTool?.kind === "tool" && liveTool.done).toBe(false);
  });

  it("nativeChromeBridge.withLiveExecution uses numeric epoch timestamps (handling fractional seconds) and preserves confirmed empty titles", () => {
    // Lexicographic string ">=" fails here because 'Z' > '.', even though .500Z is 500ms newer.
    const newerRow: Mission = {
      id: "m-frac",
      title: "Half-second newer",
      status: "awaiting_user",
      metadata_updated_at: "2026-11-18T08:00:00.500Z",
    };
    const olderOwner: Mission = {
      id: "m-frac",
      title: "Whole-second older",
      status: "active",
      metadata_updated_at: "2026-11-18T08:00:00Z",
    };
    const [preservedNewer] = withLiveExecution([newerRow], new Map([[olderOwner.id, olderOwner]]));
    expect(preservedNewer.title).toBe("Half-second newer");
    expect(preservedNewer.metadata_updated_at).toBe("2026-11-18T08:00:00.500Z");
    expect(preservedNewer.status).toBe("active");

    // Reverse: .500Z on owner is strictly newer than Z on row and must win.
    const [tookNewer] = withLiveExecution([olderOwner], new Map([[newerRow.id, newerRow]]));
    expect(tookNewer.title).toBe("Half-second newer");
    expect(tookNewer.metadata_updated_at).toBe("2026-11-18T08:00:00.500Z");

    // Confirmed empty "" title on newer owner must overwrite stale title (not dropped by Boolean(owner.title)).
    const confirmedEmptyOwner: Mission = {
      id: "m-empty",
      title: "",
      status: "active",
      metadata_updated_at: "2026-11-18T09:00:00Z",
    };
    const staleRow: Mission = {
      id: "m-empty",
      title: "Old non-empty title",
      status: "awaiting_user",
      metadata_updated_at: "2026-11-18T08:00:00Z",
    };
    const [cleared] = withLiveExecution([staleRow], new Map([[confirmedEmptyOwner.id, confirmedEmptyOwner]]));
    expect(cleared.title).toBe("");
    expect(cleared.metadata_updated_at).toBe("2026-11-18T09:00:00Z");

    // Confirmed empty "" title on row must NOT be overwritten by an unstamped live owner.
    const unstampedOwner: Mission = {
      id: "m-empty",
      title: "Stale draft",
      status: "active",
    };
    const [keptEmpty] = withLiveExecution([confirmedEmptyOwner], new Map([[unstampedOwner.id, unstampedOwner]]));
    expect(keptEmpty.title).toBe("");
    expect(keptEmpty.metadata_updated_at).toBe("2026-11-18T09:00:00Z");
  });

  it("QueuedMessages filters active transcript IDs via filterQueuedAgainstTranscript while preserving FIFO order", () => {
    const view = render(() =>
      QueuedMessages({
        mission: "m-queue-fifo",
        delivered: ["msg-delivered-1", "msg-delivered-2"],
        pending: [
          { id: "msg-delivered-1", text: "Already in transcript" },
          { id: "q-first", text: "First surviving follow-up" },
          { id: "msg-delivered-2", text: "Also delivered" },
          { id: "q-second", text: "Second surviving follow-up" },
        ],
      }),
    );
    const texts = Array.from(view.container.querySelectorAll(".queue-text")).map((el) => el.textContent);
    expect(texts).toEqual(["First surviving follow-up", "Second surviving follow-up"]);
    view.unmount();
  });
});
