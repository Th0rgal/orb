import { expect, it, vi } from "vitest";
import { kernelAbi } from "../src/orbKernelAbi";
import { observeAnswer } from "../src/answerRecovery";
import { storedToStream, type MissionOpenBundle } from "../src/stream";
import { flushPendingPersistedTranscripts, putTranscript } from "../src/missionCache";
import * as persistence from "../src/persistentCache";

const ref = {
  version: 1, mission: "m", job: "j", projection: "events", epoch: "9007199254740993",
  generation: "5", after: "0", through: "84", terminal: "94", message: "93", outcome: "text",
};
const page = {
  protocol: 1, mission: { id: "m", run_generation: 5 }, events: [], recovery: ref, page_max_seq: 84,
} as MissionOpenBundle;
const raw = {
  id: 2, mission_id: "m", sequence: 93, event_type: "assistant_message", timestamp: "", content: "Saved",
  metadata: { answer_generation: "5", answer_job: "j" },
};
const body = storedToStream(raw)!;
const suffix = { ...page, events: [raw], recovery: { ...ref, after: "84", through: "94" }, page_max_seq: 94 };
const prior = observeAnswer("account", "m", page, [])!;
const previous = { cursor: 84, answerObservation: prior };
const refused = { scope: "", through: 0, action: "refused", commit: false };

it("requires both coverage and the matching saved answer through the WASM adapter", () => {
  expect(prior).toMatchObject({ action: "fetchPage", through: 84, commit: true });
  expect(observeAnswer("account", "m", suffix, [], previous)?.action).toBe("fetchBody");
  const complete = observeAnswer("account", "m", suffix, [body], previous)!;
  expect(complete).toMatchObject({ action: "complete", through: 94, commit: true });
  const replay = { ...suffix, recovery: { ...suffix.recovery, after: "94" }, events: [] };
  const last = { cursor: 94, answerObservation: complete };
  expect(observeAnswer("account", "m", replay, [body], last)).toMatchObject({ action: "complete", commit: false });
  expect(observeAnswer("account", "m", replay, [{ ...body }], last)?.action).toBe("fetchBody");
  expect(observeAnswer("account", "m", suffix, [body, body], previous)).toEqual(refused);
  expect(observeAnswer("account", "m", { ...suffix, events: [raw, raw] }, [body], previous)).toEqual(refused);
});

it("checks scope and committed range independently of the live cursor", () => {
  expect(observeAnswer("account", "m", suffix, [body], { cursor: 84 })).toEqual(refused);
  for (const patch of [{ through: 83 }, { scope: "" }]) {
    expect(observeAnswer("account", "m", suffix, [body], {
      cursor: 84, answerObservation: { ...prior, ...patch },
    })).toEqual(refused);
  }
  for (const account of ["", "other"]) expect(observeAnswer(account, "m", suffix, [body], previous)).toEqual(refused);
  expect(observeAnswer("account", "m", { ...suffix, recovery: { ...suffix.recovery, epoch: "3" } }, [body], previous)).toEqual(refused);
});

it("requires absent or false preview markers on both wire layers", () => {
  for (const key of ["partial", "truncated", "inbox_preview"]) {
    for (const value of [true, "true", 0, "", false, null]) {
      for (const event of [
        { ...raw, [key]: value },
        { ...raw, metadata: { ...raw.metadata, [key]: value } },
      ]) {
        const observed = observeAnswer("account", "m", { ...suffix, events: [event] }, [storedToStream(event)!], previous);
        expect(observed?.action, JSON.stringify(event)).toBe(value == null || value === false ? "complete" : "fetchBody");
      }
    }
  }
});

it("never substitutes a preview, truncated row, partial turn or canonical text_op bubble", () => {
  for (const patch of [
    { partial: true }, { truncated: true }, { inbox_preview: true }, { success: false },
    { answer_job: "old" }, { answer_generation: "4" },
    { completion_evidence: { classification_source: "partial_turn_interrupted" } },
  ]) {
    const event = { ...raw, metadata: { ...raw.metadata, ...patch } };
    expect(observeAnswer("account", "m", { ...suffix, events: [event] }, [storedToStream(event)!], previous)?.action).toBe("fetchBody");
  }
  for (const patch of [{ inbox_preview: true }, { truncated: true }, { mission_id: "other" }, { content: "" },
    { event_type: "assistant_message_canonical" }, { event_type: "text_delta" }]) {
    const event = { ...raw, ...patch };
    expect(observeAnswer("account", "m", { ...suffix, events: [event] }, [storedToStream(event)!], previous)?.action).toBe("fetchBody");
  }
  expect(observeAnswer("account", "m", { ...suffix, events: [] }, [body], previous)?.action).toBe("fetchBody");
});

it("refuses version skew, broken ranges, unsafe cursors and malformed decimal identifiers", () => {
  for (const patch of [{ version: 2 }, { job: "" }, { mission: "other" }, { projection: "spine" },
    { after: "4" }, { through: "94" }, { epoch: "18446744073709551616" }, { generation: "6" },
    { message: "0" }, { message: "095" }, { message: "95" }, { terminal: 94 }]) {
    expect(observeAnswer("account", "m", { ...page, recovery: { ...ref, ...patch } }, [])).toEqual(refused);
  }
  const unsafe = Number.MAX_SAFE_INTEGER + 1;
  for (const patch of [{ protocol: 2 }, { page_max_seq: unsafe }, { next_cursor: unsafe, has_more: true },
    { events: [{ ...raw, sequence: unsafe }] }, { mission: { id: "m", run_generation: unsafe } }, { reset: true }]) {
    expect(observeAnswer("account", "m", { ...page, ...patch } as MissionOpenBundle, [])).toEqual(refused);
  }
  expect(observeAnswer("account", "m", { ...page, recovery: null }, [])).toBeUndefined();
});

it("distinguishes authoritative non-text outcomes from incomplete evidence", () => {
  for (const [outcome, action] of [["no_output", "noOutput"], ["failed", "failed"], ["cancelled", "cancelled"], ["incomplete", "refused"]]) {
    expect(observeAnswer("account", "m", { ...page, recovery: { ...ref, outcome, message: null } }, [])?.action).toBe(action);
  }
});

it("never persists the shadow decision or lets it advance the live cursor", () => {
  const save = vi.spyOn(persistence, "savePersistedTranscript").mockResolvedValue(undefined);
  try {
    putTranscript("shadow", { fromLog: true, items: [], stream: [], cursor: 11, answerObservation: prior });
    flushPendingPersistedTranscripts();
    const snapshot = save.mock.calls.find(args => args[1] === "shadow")?.[2];
    expect(snapshot).toMatchObject({ cursor: 11 });
    expect(snapshot).not.toHaveProperty("answerObservation");
  } finally {
    save.mockRestore();
  }
});

it("isolates shadow ABI failures from the existing open path", () => {
  const recover = vi.spyOn(kernelAbi, "orb_recover_answer_step");
  try {
    recover.mockImplementationOnce(() => { throw new Error("kernel unavailable"); });
    expect(observeAnswer("account", "m", page, [])).toEqual(refused);
    recover.mockReturnValueOnce(31);
    expect(observeAnswer("account", "m", page, [])).toEqual(refused);
    expect(observeAnswer("account", "m", { ...page, recovery: null }, [])).toBeUndefined();
    expect(recover).toHaveBeenCalledTimes(2);
  } finally {
    recover.mockRestore();
  }
});
