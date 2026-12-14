import { expect, it, vi } from "vitest";
import trace from "../../shared/orb-spec/fixtures/answer-recovery-effects.json";
import { page, raw, ref } from "./answerFixture";
import { kernelAbi } from "../src/orbKernelAbi";
import { cacheReset } from "../src/pageCache";
import * as persistence from "../src/persistentCache";
import { refreshTranscript, flushPendingPersistedTranscripts } from "../src/missionCache";
import { observeAnswer, reconcileOpen, restoreAnswer, type AnswerObservation } from "../src/answerRecovery";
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
  let durable: number | null = null;
  const check = (step: Step) => {
    flushPendingPersistedTranscripts();
    expect(effects.splice(0), step.name).toEqual(step.effects);
    expect(durable).toBe(step.checkpoint);
  };
  const save = vi.spyOn(persistence, "savePersistedTranscript").mockImplementation(async (account, id, snapshot) => {
    const { answerCheckpoint, cursor, stream: rows } = snapshot as Awaited<ReturnType<typeof refreshTranscript>>;
    durable = restoreAnswer(account, id, answerCheckpoint!, cursor, rows)!.through;
    effects.push(`store:${durable}`);
  });
  const open = vi.spyOn(stream, "getMissionOpenBundle").mockImplementation(async (_, opts) => {
    if (opts?.since === undefined) return bundle(prefix);
    const since = opts.since;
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
  cacheReset();
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const result = await refreshTranscript("m", true);
    expect(result.stream).toEqual([stream.storedToStream(bundle(exact).events[0])]);
    expect(result.answerObservation?.action).toBe("complete");
    expect(result.answerCheckpoint).toEqual({ scope: result.answerObservation!.scope, through: 94,
      terminal: "94", message: "93", outcome: "text", storedId: 2, retry: false });
    for (const row of result.stream) effects.push(`deliver:${row.sequence}`);
    check(exact);
    const replay = await reconcileOpen(() => save.mock.calls[0][0], () => {}, "m", bundle(duplicate), result.stream,
      { cursor: result.cursor, answerObservation: result.answerObservation }, () => ({}));
    expect(replay.observation?.commit).toBe(false);
    expect(replay.rows).toBe(result.stream);
    expect(replay.checkpoint).toEqual(result.answerCheckpoint);
    expect(open).toHaveBeenCalledTimes(4);
    expect(save).toHaveBeenCalledTimes(1);
    check(duplicate);
  } finally {
    open.mockRestore();
    save.mockRestore();
    cacheReset();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});
