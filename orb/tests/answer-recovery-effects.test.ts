import { createComputed, createRoot, on } from "solid-js";
import { expect, it, vi } from "vitest";
import trace from "../../shared/orb-spec/fixtures/answer-recovery-effects.json";
import { page, raw, ref } from "./answerFixture";
import { kernelAbi } from "../src/orbKernelAbi";
import { inboxTranscriptItems } from "../src/Inbox";
import { cacheReset } from "../src/pageCache";
import * as persistence from "../src/persistentCache";
import { refreshTranscript, flushPendingPersistedTranscripts, forgetPrefetchPauses,
  hydrateTranscriptFromDisk, peekTranscript } from "../src/missionCache";
import { observeAnswer, reconcileOpen, type AnswerObservation } from "../src/answerRecovery";
import * as stream from "../src/stream";

const actions = ["refused", "pending", "fetchPage", "fetchBody", "complete"];
const [prefix, gap, sparse, suffix, exact, duplicate] = trace.steps;
type Step = typeof prefix;
function bundle(step: Step, lookup = false) {
  const end = lookup ? trace.message : step.through;
  return { ...page, page_max_seq: end, events: step.row ? [{ ...raw, ...step.row }] : [],
    recovery: { ...ref, after: String(lookup ? end - 1 : step.after), through: String(end) } };
}

it("replays revision evidence and shadow decisions without I/O", async () => {
  const open = vi.spyOn(stream, "getMissionOpenBundle");
  sessionStorage.removeItem("orb.answerRecovery.canary");
  let cursor = 0;
  let previous: AnswerObservation | undefined;
  try {
    for (const step of trace.steps) {
      // v1 uses sequence as revision. Exercise independent revisions at the
      // ABI too, so the wire preview flag cannot mask a broken revision check.
      const code = kernelAbi.orb_recover_answer_step(1, 1, 1, 0, BigInt(cursor), BigInt(step.after),
        BigInt(step.through), BigInt(trace.terminal), BigInt(trace.message), BigInt(trace.revision),
        BigInt(step.row ? trace.message : 0), BigInt(step.row?.revision ?? 0));
      expect(code, step.name).toBe(step.code);
      const input = bundle(step);
      const shadow = await reconcileOpen(() => "account", () => {}, "m", input,
        input.events.map(e => stream.storedToStream(e)!), previous && { cursor, answerObservation: previous }, () => ({}));
      const obs = shadow.observation!;
      expect(shadow.active).toBe(false);
      expect(shadow.checkpoint).toBeUndefined();
      expect(obs.action).toBe(actions[code & 15]);
      expect(obs.commit).toBe(Boolean(code & 16));
      expect(obs.body?.data.content ?? null).toBe(step.visible);
      const reason = obs.action === "refused" && step.after !== cursor ? "discontinuous" :
        obs.action === "fetchBody" && step.row?.revision !== trace.revision ? "wrong-revision" : null;
      expect(reason).toBe(step.reason);
      if (obs.commit) cursor = obs.through;
      if (obs.action !== "refused") previous = obs;
      expect(cursor).toBe(step.cursor);
      expect(open).not.toHaveBeenCalled();
    }
  } finally { open.mockRestore(); }
});

it("stages sparse coverage until one materialized delivery and durable anchor", async () => {
  const effects: string[] = [];
  const win = window as unknown as { __ORB_DESKTOP__?: unknown };
  const host = win.__ORB_DESKTOP__;
  let disk: { head_raw: string; events_raw: string[] } | undefined;
  const commands: string[] = [];
  // Only the native IPC boundary is simulated. The production adapter must
  // serialize each event separately and rebuild the snapshot from strings.
  win.__ORB_DESKTOP__ = { core: { invoke: async (cmd: string, args: Record<string, unknown>) => {
    if (args.mission_id !== "m") return null;
    commands.push(cmd);
    if (cmd === "ui_cache_get_tail") return disk && { ...disk, start_idx: 0, total_events: disk.events_raw.length };
    if (cmd !== "ui_cache_put_transcript") throw Error(cmd);
    disk = { head_raw: String(args.head_raw), events_raw: [...args.events_raw as string[]] };
    effects.push(`store:${JSON.parse(disk.head_raw).cursor}`);
    return null;
  } } };
  const reset = () => {
    forgetPrefetchPauses();
    cacheReset();
    persistence.resetPersistentCacheMemoryForTest();
  };
  const subscribe = () => createRoot(dispose => {
    createComputed(on(inboxTranscriptItems("m"), items => {
      effects.push(`deliver:${items?.at(-1)?.sequence}`);
    }, { defer: true }));
    return dispose;
  });
  const check = (step: Step) => {
    vi.advanceTimersByTime(20); // Drain the coalesced subscriber notification.
    flushPendingPersistedTranscripts();
    expect(effects.splice(0), step.name).toEqual(step.effects);
    expect(disk ? JSON.parse(disk.head_raw).answerCheckpoint.through : null).toBe(step.checkpoint);
  };
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockImplementation(async (_, opts) => {
    if (opts?.since === undefined) return bundle(prefix);
    const since = opts.since;
    if (since === 94) return bundle(duplicate);
    effects.push(opts?.limit === 1 ? `body:${since + 1}` : `page:${since}`);
    if (since === 84) {
      check(prefix);
      const prior = observeAnswer("account", "m", page, [])!;
      const rejected = await reconcileOpen(() => "account", () => {}, "m", bundle(gap), [],
        { cursor: since, answerObservation: prior }, () => ({}));
      expect(rejected).toEqual({ active: true, incomplete: true });
      check(gap);
      return bundle(sparse);
    }
    if (opts?.limit !== 1) { check(sparse); return bundle(suffix); }
    check(suffix);
    return bundle(exact, true);
  });
  reset();
  vi.useFakeTimers();
  let dispose = subscribe();
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const result = await refreshTranscript("m", true);
    expect(result.stream).toEqual([stream.storedToStream(bundle(exact).events[0])]);
    expect(result.answerObservation?.action).toBe("complete");
    expect(result.answerCheckpoint).toEqual({ scope: result.answerObservation!.scope, through: 94,
      terminal: "94", message: "93", outcome: "text", storedId: 2, retry: false });
    check(exact);
    await vi.advanceTimersByTimeAsync(0); // Let the native readback finish before simulating process death.
    expect(JSON.parse(disk!.head_raw).answerObservation).toBeUndefined();
    expect(disk!.events_raw.map(e => JSON.parse(e))).toEqual(result.stream);
    dispose();
    reset();
    expect(peekTranscript("m")).toBeUndefined();
    const restored = await hydrateTranscriptFromDisk("m", { syncBump: true });
    expect(restored?.stream[0]).not.toBe(result.stream[0]);
    expect(restored?.answerObservation?.action).toBe("pending");
    expect(restored?.answerObservation?.body).toBeUndefined();
    expect(restored?.cursor).toBe(94);
    dispose = subscribe();
    const replay = await refreshTranscript("m");
    expect(replay.answerObservation).toMatchObject({ action: "complete", commit: false });
    expect(replay.answerObservation?.body).toBe(replay.stream[0]);
    expect(replay.answerCheckpoint).toEqual(result.answerCheckpoint);
    expect(open.mock.calls.map(([, opts]) => [opts?.since, opts?.limit])).toEqual([
      [undefined, undefined], [84, undefined], [92, undefined], [92, 1], [94, undefined],
    ]);
    check(duplicate);
    expect(commands).toEqual(["ui_cache_put_transcript", "ui_cache_get_tail", "ui_cache_get_tail"]);

    // Prove the reopened subscription and writer are both live. A correction
    // receives a fresh message sequence and must reach both boundaries.
    open.mockResolvedValueOnce({ ...page, page_max_seq: 96,
      recovery: { ...ref, after: "94", through: "96", terminal: "96", message: "95" },
      events: [{ ...raw, id: 3, sequence: 95, revision: 3, content: "corrected" }] });
    const correction = await refreshTranscript("m");
    expect(correction.answerObservation?.body?.data.content).toBe("corrected");
    vi.advanceTimersByTime(20);
    flushPendingPersistedTranscripts();
    expect(effects).toEqual(["deliver:95", "store:96"]);
    expect(JSON.parse(disk!.events_raw.at(-1)!).data.content).toBe("corrected");
  } finally {
    dispose();
    open.mockRestore();
    reset();
    vi.useRealTimers();
    win.__ORB_DESKTOP__ = host;
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it.each(["unavailable", "different head", "different event", "read error"])(
  "retries an identical checkpoint until native readback confirms it (%s)", async failure => {
    const win = window as unknown as { __ORB_DESKTOP__?: unknown };
    const host = win.__ORB_DESKTOP__;
    const snapshot = {
      cursor: 94, stream: [stream.storedToStream(bundle(exact).events[0])!],
      answerCheckpoint: { scope: "account", through: 94, terminal: "94", message: "93",
        outcome: "text", storedId: 2, retry: false },
    };
    let disk: { head_raw: string; events_raw: string[]; start_idx: number; total_events: number } | null = null;
    const commands: string[] = [];
    let available = false;
    win.__ORB_DESKTOP__ = { core: { invoke: async (cmd: string, args: Record<string, unknown>) => {
      commands.push(cmd);
      if (cmd === "ui_cache_get_tail") {
        if (!available && failure === "read error") throw Error("offline");
        return disk;
      }
      if (cmd !== "ui_cache_put_transcript") throw Error(cmd);
      if (!available && failure === "unavailable") return null;
      disk = { head_raw: String(args.head_raw), events_raw: [...args.events_raw as string[]],
        start_idx: 0, total_events: 1 };
      if (!available && failure === "different head") disk.head_raw = JSON.stringify({ cursor: 92 });
      if (!available && failure === "different event") disk.events_raw = ["{}"];
      return null;
    } } };
    persistence.resetPersistentCacheMemoryForTest();
    const save = () => persistence.savePersistedTranscript("account", "m", snapshot);
    try {
      await save();
      if (failure === "unavailable") expect(disk).toBeNull();
      available = true;
      await save();
      expect(disk).toMatchObject({
        head_raw: JSON.stringify({ cursor: 94, answerCheckpoint: snapshot.answerCheckpoint }),
        events_raw: snapshot.stream.map(row => JSON.stringify(row)),
      });
      const attempt = ["ui_cache_put_transcript", "ui_cache_get_tail"];
      expect(commands).toEqual([...attempt, ...attempt]);
      await save();
      expect(commands).toEqual([...attempt, ...attempt]);
    } finally {
      win.__ORB_DESKTOP__ = host;
      persistence.resetPersistentCacheMemoryForTest();
    }
  },
);
