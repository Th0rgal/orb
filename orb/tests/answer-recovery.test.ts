import { cacheReset as resetFixture } from "../src/pageCache";
import { page, raw, ref } from "./answerFixture";
import { beforeEach, expect, it, vi } from "vitest";
import { kernelAbi } from "../src/orbKernelAbi";
import { observeAnswer, recoverAnswer } from "../src/answerRecovery";
import { storedToStream, type MissionOpenBundle } from "../src/stream";
import { flushPendingPersistedTranscripts, putTranscript } from "../src/missionCache";
import * as persistence from "../src/persistentCache";

// Each fixture seeds a separate history for the same mission ID.
// The observed answer may be ahead of the consumed page ending at 84.
const consumedPage = { cursor: 84, rawIntervals: [[1, 84]] as [number, number][] };
beforeEach(() => resetFixture());

const exactBody = (event: typeof raw) => ({
  ...page, events: [event], page_max_seq: 93, next_cursor: 93,
  recovery: { ...ref, after: "92", through: "93" },
});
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
    putTranscript("shadow", { fromLog: true, items: [], stream: [], cursor: 11, rawIntervals: [[1, 11]], answerObservation: prior });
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

it("fills the 84–94 gap once and fetches only the named missing body", async () => {
  const read = {
    page: vi.fn(async () => ({ ...suffix, events: [] })),
    body: vi.fn(async () => exactBody(raw)), current: () => true,
  };
  const recovered = await recoverAnswer("account", "m", page, [], undefined, read);
  expect(read.page.mock.calls).toEqual([[84]]);
  expect(read.body.mock.calls).toEqual([[93]]);
  expect(recovered?.observation).toMatchObject({ action: "complete", through: 94 });
  expect(recovered?.rows).toEqual([body]);
});

it("does not fetch an answer twice when the suffix already included it", async () => {
  const read = { page: async () => suffix, body: vi.fn(), current: () => true };
  const result = await recoverAnswer("account", "m", page, [body], undefined, read);
  expect(result?.observation.action).toBe("complete");
  expect(result?.rows).toEqual([body]);
  expect(read.body).not.toHaveBeenCalled();
});

it("drops a late reply after an account switch, a wrong attempt or a conflicting terminal", async () => {
  for (const patch of [{ job: "other" }, { terminal: "95" }, { epoch: "77" }]) {
    const read = { page: async () => ({ ...suffix, recovery: { ...suffix.recovery, ...patch } }),
      body: vi.fn(), current: () => true };
    expect(await recoverAnswer("account", "m", page, [], undefined, read)).toBeUndefined();
    expect(read.body).not.toHaveBeenCalled();
  }
  let current = true;
  const read = { page: async () => { current = false; return suffix; }, body: vi.fn(), current: () => current };
  expect(await recoverAnswer("account", "m", page, [], undefined, read)).toBeUndefined();
});

it("replaces a replayed preview with the exact body even after stream conversion", async () => {
  for (const key of ["partial", "truncated", "inbox_preview"]) {
    for (const event of [
      { ...raw, [key]: true, content: "Checking" },
      { ...raw, metadata: { ...raw.metadata, [key]: true }, content: "Checking" },
    ]) {
      const read = { page: async () => ({ ...suffix, events: [event] }),
        body: vi.fn(async () => exactBody(raw)), current: () => true };
      const recovered = await recoverAnswer("account", "m", page, [], undefined, read);
      expect(read.body.mock.calls).toEqual([[93]]);
      expect(recovered?.observation.action, JSON.stringify(event)).toBe("complete");
      expect(recovered?.rows).toEqual([body]);
    }
  }
});

it("rejects a changed storage identity even when a preview was incomplete", async () => {
  for (const other of [{ id: 8 }, { event_id: "other" }]) {
    const preview = { ...raw, event_id: "original", inbox_preview: true };
    const read = { page: vi.fn(), body: async () => exactBody({ ...preview, inbox_preview: false, ...other }), current: () => true };
    expect(await recoverAnswer("account", "m", { ...suffix, events: [preview] },
      [storedToStream(preview)!], previous, read)).toBeUndefined();
  }
});

it("does not reuse a complete row with conflicting final evidence", async () => {
  for (const patch of [{ success: false }, { revision: 3 }, { bubble_id: "other" }]) {
    const event = { ...raw, metadata: { ...raw.metadata, ...patch } };
    const read = { page: async () => ({ ...suffix, events: [event] }), body: vi.fn(), current: () => true };
    expect(await recoverAnswer("account", "m", page, [body], undefined, read)).toBeUndefined();
  }
});

it("does not downgrade a complete row to a preview with identical content", async () => {
  const read = { page: async () => ({ ...suffix, events: [{ ...raw, truncated: true }] }),
    body: vi.fn(async () => null), current: () => true };
  expect(await recoverAnswer("account", "m", page, [body], undefined, read)).toBeUndefined();
  expect(read.body).not.toHaveBeenCalled();
});

it("keeps the preview on wrong or missing body evidence", async () => {
  const preview = { ...body, data: { ...body.data, partial: true, content: "Checking" } };
  for (const row of [undefined, { ...raw, mission_id: "other" }, { ...raw, truncated: true },
      { ...raw, metadata: { ...raw.metadata, answer_job: "old" } }]) {
    const read = { page: async () => ({ ...suffix, events: [] }), body: async () => row ? exactBody(row) : null, current: () => true };
    const result = await recoverAnswer("account", "m", page, [preview], undefined, read);
    expect(result?.observation.action).toBe("retry");
    expect(result?.rows).toEqual([preview]);
  }
});

it("stops a stalled range request and does not replace a conflicting immutable row", async () => {
  const stalled = { ...page, recovery: { ...ref, after: "84" } };
  const read = { page: vi.fn(async () => stalled), body: vi.fn(), current: () => true };
  const result = await recoverAnswer("account", "m", page, [], undefined, read);
  expect(result?.observation.action).toBe("retry");
  expect(read.page).toHaveBeenCalledTimes(1);
  expect(read.body).not.toHaveBeenCalled();
  const conflict = { ...body, data: { ...body.data, content: "Different" } };
  const lookup = { page: async () => ({ ...suffix, events: [] }), body: async () => exactBody(raw), current: () => true };
  expect(await recoverAnswer("account", "m", page, [conflict], undefined, lookup)).toBeUndefined();
});

it("the canary loads the exact body through the authenticated event reader and rollback stops extra requests", async () => {
  const { setConnection } = await import("../src/api");
  const { refreshTranscript } = await import("../src/missionCache");
  setConnection("http://answer-recovery.test", "jwt");
  const id = "m";
  const urls: URL[] = [];
  vi.stubGlobal("fetch", vi.fn(async (input: RequestInfo | URL) => {
    const url = new URL(String(input));
    urls.push(url);
    if (url.searchParams.get("limit") === "1") return Response.json(exactBody(raw));
    return Response.json({ ...suffix, recovery: { ...suffix.recovery, after: "0" }, events: [],
      queue: [], next_cursor: 94, max_seq: 94, has_more: false, reset: false });
  }));
  try {
    sessionStorage.setItem("orb.answerRecovery.canary", id);
    const result = await refreshTranscript(id, true);
    expect(result.answerObservation?.action).toBe("complete");
    expect(result.stream).toContainEqual(body);
    expect(urls).toHaveLength(2);
    expect(urls[1].searchParams.get("since_seq")).toBe("92");
    expect(urls[1].searchParams.get("limit")).toBe("1");
    sessionStorage.removeItem("orb.answerRecovery.canary");
    const shadow = await refreshTranscript(id, true);
    expect(shadow.answerObservation?.action).toBe("fetchBody");
    expect(urls).toHaveLength(3);
  } finally {
    sessionStorage.removeItem("orb.answerRecovery.canary");
    vi.unstubAllGlobals();
  }
});

it("refuses a conflicting immutable answer delivered inside a later page", async () => {
  const priorBody = storedToStream({ ...raw, content: "Existing" })!;
  const read = { page: async () => suffix, body: vi.fn(), current: () => true };
  expect(await recoverAnswer("account", "m", page, [priorBody], undefined, read)).toBeUndefined();
  expect(read.body).not.toHaveBeenCalled();
});

it("replaces a real stored preview or truncated answer with its verified body", async () => {
  for (const flag of [{ inbox_preview: true }, { truncated: true }, { metadata: { ...raw.metadata, truncated: true } }]) {
    const preview = { ...raw, ...flag, content: "Preview" };
    const read = { page: vi.fn(), body: async () => exactBody(raw), current: () => true };
    const result = await recoverAnswer("account", "m", { ...suffix, events: [preview] },
      [storedToStream(preview)!], previous, read);
    expect(result?.observation.action).toBe("complete");
    expect(result?.rows).toEqual([body]);
  }
});

it("rejects a matching answer row returned after an epoch change", async () => {
  const exact = exactBody(raw);
  const read = { page: vi.fn(), current: () => true,
    body: async () => ({ ...exact, recovery: { ...exact.recovery, epoch: "4" } }) };
  expect(await recoverAnswer("account", "m", { ...suffix, events: [] }, [], previous, read)).toBeUndefined();
});

it("reanchors a pre-terminal disk cursor once before accepting a saved answer", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const transport = await import("../src/stream");
  const open = vi.spyOn(transport, "getMissionOpenBundle");
  const id = "m";
  sessionStorage.setItem("orb.answerRecovery.canary", id);
  try {
    putTranscript(id, { cursor: 84, items: [], stream: [storedToStream({ ...raw, sequence: 84, id: 1, content: "Earlier" })!] });
    open.mockResolvedValueOnce(suffix).mockResolvedValueOnce({
      ...suffix, recovery: { ...suffix.recovery, after: "0" },
    });
    const snap = await refreshTranscript(id);
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([84, undefined]);
    expect(snap.answerObservation?.action).toBe("complete");
    expect(snap.cursor).toBe(94);
    expect(snap.answerObservation?.body?.data.content).toBe("Saved");
  } finally {
    sessionStorage.removeItem("orb.answerRecovery.canary");
    open.mockRestore();
  }
});

it("guards the first /open and forced retry before either can overwrite an overlapping live row", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const earlier = { ...raw, event_id: "original" };
  const full = { ...suffix, recovery: { ...suffix.recovery, after: "0" } };
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    for (const [cached, incoming] of [
      [{ ...earlier, partial: true, content: "Checking" }, { ...earlier, id: 3 }],
      [{ ...earlier, partial: true, content: "Checking" }, { ...earlier, event_id: "other" }],
      [earlier, { ...earlier, metadata: { ...raw.metadata, revision: 3 } }],
      [earlier, { ...earlier, truncated: true }],
      [earlier, { ...earlier, content: "Conflict" }],
    ] as const) {
      const row = storedToStream(cached)!;
      resetFixture();
      putTranscript("m", { ...consumedPage, items: [], stream: [row], answerObservation: observeAnswer(historyScope(), "m", page, []) });
      open.mockReset().mockResolvedValueOnce({ ...suffix, events: [incoming] }).mockResolvedValueOnce({ ...full, events: [incoming] });
      for (const force of [false, true]) {
        const snap = await refreshTranscript("m", force);
        expect(snap.answerIncomplete).toBe(true);
        expect(snap.cursor).toBe(84);
        expect(peekTranscript("m")?.stream).toEqual([row]);
        expect(peekTranscript("m")?.answerObservation?.action).not.toBe("complete");
      }
      expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([84, undefined]);
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("allows a replacement identity after a fresh epoch or explicit server reset", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    for (const reset of [false, true]) {
      const changed = { ...suffix, reset, recovery: { ...suffix.recovery, epoch: reset ? ref.epoch : "42" } };
      resetFixture();
      putTranscript("m", { ...consumedPage, items: [], stream: [storedToStream({ ...raw, id: 5, content: "Old" })!],
        answerObservation: observeAnswer(historyScope(), "m", page, []) });
      open.mockReset().mockResolvedValueOnce(changed).mockResolvedValueOnce({
        ...changed, reset: false, recovery: { ...changed.recovery, after: "0" },
      });
      const snap = await refreshTranscript("m");
      expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([84, undefined]);
      expect(snap.answerObservation?.action).toBe("complete");
      expect(snap.stream).toEqual([body]);
      expect(snap.cursor).toBe(94);
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("retains a disk row on conflicting exact recovery and accepts a matching retry", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const old = storedToStream({ ...raw, partial: true, content: "Checking", event_id: "original" })!;
  const full = { ...suffix, recovery: { ...suffix.recovery, after: "0" }, events: [] };
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { ...consumedPage, items: [], stream: [old] });
    open.mockResolvedValueOnce(suffix).mockResolvedValueOnce(full).mockResolvedValueOnce(exactBody(raw));
    const conflict = await refreshTranscript("m");
    expect(conflict.answerIncomplete).toBe(true);
    expect(peekTranscript("m")?.stream).toEqual([old]);
    expect(conflict.cursor).toBe(84);
    const matching = { ...raw, event_id: "original" };
    open.mockResolvedValueOnce(full).mockResolvedValueOnce(exactBody(matching));
    const result = await refreshTranscript("m", true);
    expect(result.answerObservation?.action).toBe("complete");
    expect(result.stream).toEqual([storedToStream(matching)]);
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([84, undefined, 92, undefined, 92]);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("requires visible evidence to match storage and rejects blank content", () => {
  for (const row of [
    { ...body, eventId: "other" },
    { ...body, data: { ...body.data, revision: 3 } },
    { ...body, data: { ...body.data, bubble_id: "other" } },
  ]) expect(observeAnswer("account", "m", suffix, [row], previous)?.action).toBe("fetchBody");
  const blank = { ...raw, content: " \n" };
  expect(observeAnswer("account", "m", { ...suffix, events: [blank] },
    [storedToStream(blank)!], previous)?.action).toBe("fetchBody");
});

it("can attest a live answer missing its storage ID, but never a conflicting one arriving mid-read", async () => {
  const { refreshTranscript, peekTranscript, applyLiveEventsToTranscriptCache } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const earlier = storedToStream({ ...raw, id: 1, sequence: 84, content: "Earlier" })!;
    const event = { ...raw, event_id: "known" };
    for (const eventId of ["other", "known"]) {
      resetFixture();
      putTranscript("m", { ...consumedPage, items: [], stream: [earlier],
        answerObservation: observeAnswer(historyScope(), "m", page, []) });
      open.mockResolvedValueOnce({ ...suffix, events: [] }).mockImplementationOnce(async () => {
        applyLiveEventsToTranscriptCache("m", [
          { type: "assistant_message", sequence: 93, eventId, data: { content: "Saved" } },
        ]);
        return exactBody(event);
      });
      const result = await refreshTranscript("m");
      if (eventId === "known") {
        expect(result.answerObservation?.action).toBe("complete");
        expect(result.answerObservation?.body?.storedId).toBe(2);
      } else {
        expect(result.answerIncomplete).toBe(true);
        expect(peekTranscript("m")?.stream.at(-1)?.eventId).toBe("other");
      }
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("a changed job in the same epoch re-anchors coverage without discarding conflicting evidence", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const changed = { ...suffix, recovery: { ...suffix.recovery, job: "replacement" },
    events: [{ ...raw, metadata: { ...raw.metadata, answer_job: "replacement" } }] };
  const old = storedToStream({ ...raw, id: 8, content: "Previous" })!;
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { ...consumedPage, items: [], stream: [old],
      answerObservation: observeAnswer(historyScope(), "m", page, []) });
    open.mockResolvedValueOnce(changed).mockResolvedValueOnce({
      ...changed, recovery: { ...changed.recovery, after: "0" },
    });
    const result = await refreshTranscript("m");
    expect(result.answerIncomplete).toBe(true);
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([84, undefined]);
    expect(peekTranscript("m")?.stream).toEqual([old]);
    expect(result.cursor).toBe(84);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("a delayed fresh tail preserves later live answers", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const later = storedToStream({ ...raw, sequence: 99, id: 8, content: "Later" })!;
    putTranscript("m", { ...consumedPage, items: [], stream: [later] });
    open.mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, after: "0" } });
    const result = await refreshTranscript("m", true);
    expect(result.stream.map(e => e.sequence)).toContain(99);
    expect(result.cursor).toBe(94);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("a live conflict with an earlier suffix row while awaiting exact read survives", async () => {
  const { refreshTranscript, applyLiveEventsToTranscriptCache } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const earlier = storedToStream({ ...raw, id: 1, sequence: 84, content: "Earlier" })!;
    putTranscript("m", { ...consumedPage, items: [], stream: [earlier], answerObservation: observeAnswer(historyScope(), "m", page, []) });
    open.mockResolvedValueOnce({ ...suffix, events: [{ ...raw, sequence: 90, id: 6, event_id: "incoming" }] }).mockImplementationOnce(async () => {
      applyLiveEventsToTranscriptCache("m", [{ type: "assistant_message", sequence: 90, eventId: "live", data: { content: "Different" } }]);
      return exactBody(raw);
    });
    const result = await refreshTranscript("m");
    expect(result.stream.find(e => e.sequence === 90)?.eventId).toBe("live");
    expect(result.answerIncomplete).toBe(true);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("a non-target answer from another mission is never published", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { ...consumedPage, items: [], stream: [body] });
    open.mockResolvedValueOnce({
      ...suffix, recovery: { ...suffix.recovery, after: "0" },
      events: [{ ...raw, sequence: 90, mission_id: "other", id: 12, content: "wrong mission" }, raw],
    });
    const result = await refreshTranscript("m", true);
    expect(result.stream.some(e => e.sequence === 90)).toBe(false);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("switching mission canaries during an exact read aborts without clobbering either cache", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { ...consumedPage, items: [], stream: [body] });
    putTranscript("other", { cursor: 13, rawIntervals: [[1, 13]], items: [], stream: [] });
    open.mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, after: "0" }, events: [] }).mockImplementationOnce(async () => {
      sessionStorage.setItem("orb.answerRecovery.canary", "other");
      return exactBody(raw);
    });
    await expect(refreshTranscript("m", true)).rejects.toMatchObject({ name: "AbortError" });
    expect(peekTranscript("m")?.cursor).toBe(84);
    expect(peekTranscript("other")?.cursor).toBe(13);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("validates the whole initial tail and spine on cold opens and after reset", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const { cacheReset } = await import("../src/pageCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const old = storedToStream({ ...raw, sequence: 84, content: "Old" })!;
  const foreign = { ...raw, sequence: 90, mission_id: "other", id: 8, content: "Foreign" };
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    for (const reset of [false, true]) {
      for (const field of ["events", "spine"]) {
        cacheReset();
        open.mockReset();
        if (reset) {
          putTranscript("m", { ...consumedPage, items: [], stream: [old] });
          open.mockResolvedValueOnce({ ...suffix, reset: true });
        }
        open.mockResolvedValueOnce({
          ...suffix, recovery: { ...suffix.recovery, after: "0" },
          [field]: field === "events" ? [foreign, raw] : [foreign],
        });
        const result = await refreshTranscript("m", !reset);
        expect(result.answerIncomplete).toBe(true);
        expect(result.stream).toEqual(reset ? [old] : []);
        expect(peekTranscript("m")?.cursor).toBe(reset ? 84 : undefined);
        expect(open).toHaveBeenCalledTimes(reset ? 2 : 1);
      }
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("checks intermediate pages again if a live conflict arrives during a later range read", async () => {
  const { refreshTranscript, applyLiveEventsToTranscriptCache } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const earlier = { ...raw, id: 1, sequence: 84, content: "Earlier" };
    putTranscript("m", { ...consumedPage, items: [], stream: [storedToStream(earlier)!] });
    open.mockResolvedValueOnce({ ...page, events: [earlier] }).mockResolvedValueOnce({
      ...suffix, page_max_seq: 90, recovery: { ...suffix.recovery, through: "90" },
      events: [{ ...raw, sequence: 90, id: 6, event_id: "old" }],
    }).mockImplementationOnce(async () => {
      applyLiveEventsToTranscriptCache("m", [
        { type: "assistant_message", sequence: 90, eventId: "live", data: { content: "Different" } },
      ]);
      return { ...suffix, recovery: { ...suffix.recovery, after: "90" } };
    });
    const result = await refreshTranscript("m", true);
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([undefined, 84, 90]);
    expect(result.stream.find(e => e.sequence === 90)?.eventId).toBe("live");
    expect(result.cursor).toBe(84);
    expect(result.answerIncomplete).toBe(true);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("never commits a refused cold page or a stale suffix after reset", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const { cacheReset } = await import("../src/pageCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    cacheReset();
    open.mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, after: "0", generation: "7" } });
    const refused = await refreshTranscript("m", true);
    expect(refused.answerIncomplete).toBe(true);
    expect(refused.cursor).toBeUndefined();
    expect(refused.stream).toEqual([]);

    const old = storedToStream({ ...raw, sequence: 84, content: "Earlier" })!;
    putTranscript("m", { items: [], stream: [old], cursor: 84 });
    open.mockResolvedValueOnce({ ...page, reset: true, recovery: null })
      .mockResolvedValueOnce(page).mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, job: "other" } });
    const stale = await refreshTranscript("m");
    expect(stale.answerIncomplete).toBe(true);
    expect(stale.stream).toEqual([old]);
    expect(stale.cursor).toBe(84);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("resumes a validated suffix after a failed range read, including terminal non-text outcomes", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  const mid = { ...raw, sequence: 90, id: 8, content: "Progress" };
  try {
    for (const [outcome, action] of [["no_output", "noOutput"], ["failed", "failed"], ["cancelled", "cancelled"]]) {
      resetFixture();
      putTranscript("m", { items: [], stream: [] });
      open.mockReset().mockResolvedValueOnce(page)
        .mockResolvedValueOnce({ ...suffix, events: [mid], page_max_seq: 90,
          recovery: { ...suffix.recovery, through: "90" } }).mockResolvedValueOnce(null);
      const retry = await refreshTranscript("m", true);
      expect(retry.answerIncomplete).toBe(true);
      expect(retry.answerObservation?.action).toBe("retry");
      expect(retry.cursor).toBe(90);
      expect(retry.stream).toEqual([storedToStream(mid)]);
      open.mockResolvedValueOnce({ ...suffix, events: [], recovery: {
        ...suffix.recovery, after: "90", terminal: "95", outcome, message: null,
      } });
      const done = await refreshTranscript("m");
      expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([undefined, 84, 90, 90]);
      expect(done.answerObservation?.action).toBe(action);
      expect(done.stream).toEqual([storedToStream(mid)]);
      expect(done.cursor).toBe(94);
      expect(done.answerIncomplete).toBeUndefined();
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("commits coverage with rows, resumes after a cold restart and drops coverage on body eviction", async () => {
  const { refreshTranscript, hydrateTranscriptFromDisk, applyLiveEventsToTranscriptCache } = await import("../src/missionCache");
  const { cacheReset } = await import("../src/pageCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const win = window as unknown as { __ORB_DESKTOP__?: unknown };
  const host = win.__ORB_DESKTOP__;
  let disk: { head_raw: string; events_raw: string[] } | undefined;
  const restart = () => {
    cacheReset();
    persistence.resetPersistentCacheMemoryForTest();
    return hydrateTranscriptFromDisk("m");
  };
  flushPendingPersistedTranscripts();
  win.__ORB_DESKTOP__ = { core: { invoke: async (cmd: string, args: Record<string, unknown>) => {
    if (args.scope !== historyScope() || args.mission_id !== "m") return null;
    if (cmd === "ui_cache_put_transcript") {
      disk = { head_raw: String(args.head_raw), events_raw: [...args.events_raw as string[]] };
      return null;
    }
    if (cmd === "ui_cache_get_tail") return disk;
    throw new Error(cmd);
  } } };
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { items: [], stream: [] });
    const mid = { ...raw, event_type: "user_message", sequence: 90, id: 8, content: "Question" };
    open.mockResolvedValueOnce(page).mockResolvedValueOnce({ ...suffix, events: [mid], page_max_seq: 90,
      recovery: { ...suffix.recovery, through: "90" } }).mockResolvedValueOnce(null);
    const first = await refreshTranscript("m", true);
    expect(first.cursor).toBe(90);
    applyLiveEventsToTranscriptCache("m", [storedToStream({ ...raw, sequence: 99, id: 10, content: "Later" })!]);
    flushPendingPersistedTranscripts();
    const restored = await restart();
    expect(restored?.answerIncomplete).toBe(true);
    expect(restored?.answerObservation?.action).toBe("retry");
    expect(restored?.cursor).toBe(90);
    expect(restored?.stream.map(row => row.sequence)).toEqual([90, 99]);
    // A resumed open already asked for the suffix. An empty answer to
    // that request is a stall, not a reason to issue it twice.
    open.mockResolvedValueOnce({ ...page, page_max_seq: undefined,
      recovery: { ...ref, after: "90", through: "90" } }).mockResolvedValue(null);
    const stalled = await refreshTranscript("m");
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([undefined, 84, 90, 90]);
    expect(stalled.answerObservation?.action).toBe("retry");
    expect(stalled.cursor).toBe(90);
    expect(stalled.stream).toEqual(restored?.stream);
    // A later reconnect can advance and fetch a second, different range.
    open.mockResolvedValueOnce({ ...page, has_more: true, page_max_seq: 92,
      recovery: { ...ref, after: "90", through: "92" } })
      .mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, after: "92" } });
    const done = await refreshTranscript("m");
    expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual([undefined, 84, 90, 90, 90, 92]);
    expect(done.answerObservation?.action).toBe("complete");
    expect(done.stream.map(row => row.sequence)).toEqual([90, 93, 99]);
    expect(done.cursor).toBe(94);
    // Simulated crash before the pending write leaves the previous complete record.
    expect((await restart())?.cursor).toBe(90);
    flushPendingPersistedTranscripts();
    const published = await restart();
    expect(published?.cursor).toBe(94);
    expect(published?.stream.map(row => row.sequence)).toEqual([90, 93, 99]);
    expect(published?.answerObservation?.action).not.toBe("complete");
    disk!.events_raw = disk!.events_raw.filter(row => JSON.parse(row).sequence !== 93);
    const evicted = await restart();
    expect(evicted?.cursor).toBeUndefined();
    expect(evicted?.answerIncomplete).toBe(true);
    expect(evicted?.answerObservation).toBeUndefined();
  } finally {
    win.__ORB_DESKTOP__ = host;
    persistence.resetPersistentCacheMemoryForTest();
    cacheReset();
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("rejects a conflicting terminal replay and a canary switch during the initial request", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { items: [], stream: [] });
    const good = { ...suffix, recovery: { ...suffix.recovery, after: "0" } };
    open.mockResolvedValueOnce(good);
    const complete = await refreshTranscript("m", true);
    expect(complete.answerObservation?.action).toBe("complete");
    for (const terminal of ["94", "92"]) {
      open.mockResolvedValueOnce({ ...good, events: [], recovery: {
        ...good.recovery, terminal, outcome: "no_output", message: null,
      } });
      const stale = await refreshTranscript("m", true);
      expect(stale.answerIncomplete).toBe(true);
      expect(stale.stream).toEqual(complete.stream);
      expect(stale.cursor).toBe(94);
    }
    open.mockImplementationOnce(async () => {
      sessionStorage.removeItem("orb.answerRecovery.canary");
      return { ...good, events: [] };
    });
    await expect(refreshTranscript("m", true)).rejects.toMatchObject({ name: "AbortError" });
    expect(peekTranscript("m")?.stream).toEqual(complete.stream);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("reanchors after a retry conflict or rollback instead of replaying the rejected cursor", async () => {
  const { refreshTranscript } = await import("../src/missionCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const mid = { ...raw, sequence: 90, id: 8, content: "Progress" };
  const full = { ...suffix, recovery: { ...suffix.recovery, after: "0" }, events: [mid, raw] };
  try {
    for (const rollback of [true, false]) {
      sessionStorage.setItem("orb.answerRecovery.canary", "m");
      resetFixture();
      putTranscript("m", { items: [], stream: [] });
      open.mockReset().mockResolvedValueOnce({ ...page, events: [mid], page_max_seq: 90,
        recovery: { ...ref, through: "90" } }).mockResolvedValueOnce(null);
      const retry = await refreshTranscript("m", true);
      expect(retry.answerObservation?.action).toBe("retry");
      if (rollback) sessionStorage.removeItem("orb.answerRecovery.canary");
      else {
        open.mockResolvedValueOnce({ ...suffix, recovery: {
          ...suffix.recovery, after: "90", message: null, outcome: "failed",
        } });
        const rejected = await refreshTranscript("m");
        expect(rejected.answerIncomplete).toBe(true);
        expect(rejected.cursor).toBe(90);
        expect(rejected.stream).toEqual(retry.stream);
      }
      open.mockResolvedValueOnce(full);
      const done = await refreshTranscript("m");
      expect(open.mock.calls.map(([, opts]) => opts?.since)).toEqual(rollback ? [undefined, 90, undefined] : [undefined, 90, 90, undefined]);
      expect(done.stream.map(row => row.sequence)).toEqual([90, 93]);
      expect(done.cursor).toBe(94);
    }
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("retains the selected mission and requires retry if the recovery module cannot load", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const { cacheReset } = await import("../src/pageCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const unavailable = vi.fn(() => { throw new Error("failed to load recovery chunk"); });
  vi.doMock("../src/answerRecovery", unavailable);
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    const existing = storedToStream({ ...raw, sequence: 84, content: "Original" })!;
    const changed = { ...raw, sequence: 84, content: "Conflict" };
    for (const bundle of [{ ...suffix, events: [changed] }, { ...page, reset: true, recovery: null }]) {
      cacheReset();
      putTranscript("m", { items: [], stream: [existing], cursor: 84 });
      open.mockResolvedValueOnce(bundle);
      const refused = await refreshTranscript("m");
      expect(refused.answerIncomplete).toBe(true);
      expect(refused.cursor).toBe(84);
      expect(refused.stream).toEqual([existing]);
      expect(peekTranscript("m")?.stream).toEqual([existing]);
    }
    expect(unavailable).toHaveBeenCalled();
    expect(open).toHaveBeenCalledTimes(2);
    vi.doUnmock("../src/answerRecovery");
    open.mockResolvedValueOnce({ ...suffix, recovery: { ...suffix.recovery, after: "0" } });
    const retry = await refreshTranscript("m", true);
    expect(retry.answerIncomplete).toBeUndefined();
    expect(retry.cursor).toBe(94);
    expect(retry.stream).toContainEqual(body);
  } finally {
    vi.doUnmock("../src/answerRecovery");
    sessionStorage.removeItem("orb.answerRecovery.canary");
    open.mockRestore();
    cacheReset();
  }
});

it("keeps disk rows visible without trusting a checkpoint if the adapter fails to load", async () => {
  const { hydrateTranscriptFromDisk, refreshTranscript } = await import("../src/missionCache");
  const { cacheReset } = await import("../src/pageCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const existing = storedToStream({ ...raw, sequence: 84, content: "Original" })!;
  const disk = vi.spyOn(persistence, "loadPersistedTranscriptTail").mockResolvedValue({
    snapshot: { fromLog: true, stream: [existing], cursor: 84, answerCheckpoint: { through: 84 } },
    startIdx: 0, totalEvents: 1,
  });
  vi.doMock("../src/answerRecovery", () => { throw new Error("failed to load recovery chunk"); });
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    cacheReset();
    const restored = await hydrateTranscriptFromDisk("m");
    expect(restored?.stream).toEqual([existing]);
    expect(restored?.answerIncomplete).toBe(true);
    expect(restored?.cursor).toBeUndefined();
    open.mockResolvedValueOnce(suffix);
    const refused = await refreshTranscript("m");
    expect(open.mock.calls[0][1]?.since).toBeUndefined();
    expect(refused.stream).toEqual([existing]);
    expect(refused.cursor).toBeUndefined();
    expect(refused.answerIncomplete).toBe(true);

    sessionStorage.removeItem("orb.answerRecovery.canary");
    open.mockResolvedValueOnce(suffix);
    const legacy = await refreshTranscript("m");
    expect(legacy.answerIncomplete).toBeFalsy();
    expect(legacy.cursor).toBe(94);
  } finally {
    vi.doUnmock("../src/answerRecovery");
    disk.mockRestore();
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
    cacheReset();
  }
});

it("retains a preview and cursor after a malformed delivery so a valid forced retry can replace it", async () => {
  const { refreshTranscript, peekTranscript } = await import("../src/missionCache");
  const { historyScope } = await import("../src/resourceCache");
  const open = vi.spyOn(await import("../src/stream"), "getMissionOpenBundle");
  const preview = storedToStream({ ...raw, content: "Checking", partial: true })!;
  const full = { ...suffix, recovery: { ...suffix.recovery, after: "0" } };
  sessionStorage.setItem("orb.answerRecovery.canary", "m");
  try {
    putTranscript("m", { ...consumedPage, items: [], stream: [preview],
      answerObservation: observeAnswer(historyScope(), "m", page, []) });
    const corrupt = { ...raw, content: "Corrupt", partial: "true" as unknown as boolean };
    open.mockResolvedValue(null).mockResolvedValueOnce({ ...full, events: [corrupt] });
    expect(await refreshTranscript("m", true)).toMatchObject({ answerIncomplete: true, cursor: 84 });
    expect(peekTranscript("m")?.stream).toEqual([preview]);
    open.mockResolvedValueOnce(full);
    const retry = await refreshTranscript("m", true);
    expect(retry.answerObservation?.action).toBe("complete");
    expect(retry.stream).toContainEqual(body);
  } finally {
    open.mockRestore();
    sessionStorage.removeItem("orb.answerRecovery.canary");
  }
});

it("rejects malformed markers before normalization even without an overlapping row", async () => {
  for (const key of ["partial", "truncated", "inbox_preview"]) {
    for (const event of [{ ...raw, [key]: "false" }, { ...raw, metadata: { ...raw.metadata, [key]: 1 } }]) {
      const bad = { ...suffix, events: [event] };
      const read = { page: async () => bad, body: async () => exactBody(event), current: () => true };
      expect(await recoverAnswer("account", "m", bad, [], previous, read)).toBeUndefined();
      expect(await recoverAnswer("account", "m", page, [], undefined, read)).toBeUndefined();
      expect(await recoverAnswer("account", "m", { ...suffix, events: [] }, [], previous, read)).toBeUndefined();
    }
  }
});

it("requires a matching saved row even when live text and assistant history agree", async () => {
  const mission = { ...page.mission!, history: [{ role: "assistant", content: raw.content }] };
  const missing = { ...suffix, mission, events: [] };
  const live = { type: "assistant_message", sequence: 93, data: { content: raw.content } };
  expect(observeAnswer("account", "m", missing, [], previous)?.action).toBe("fetchBody");
  expect(observeAnswer("account", "m", suffix, [live], previous)?.action).toBe("fetchBody");
  const read = { page: vi.fn(), body: async () => exactBody(raw), current: () => true };
  const saved = await recoverAnswer("account", "m", missing, [live], previous, read);
  expect(saved?.observation).toMatchObject({ action: "complete", body: { storedId: 2 } });
  expect(saved?.rows).toEqual([body]);
  const conflict = { ...live, data: { content: "Different" } };
  expect(await recoverAnswer("account", "m", missing, [conflict], previous, read)).toBeUndefined();
});

it("does not use one true marker to bypass a malformed live flag or canonical spine row", async () => {
  const live = { type: "assistant_message", sequence: 93, data: { content: "Checking", partial: true, truncated: "false" } };
  const read = { page: async () => suffix, body: vi.fn(), current: () => true };
  expect(await recoverAnswer("account", "m", page, [live], undefined, read)).toBeUndefined();
  const canonical = { ...raw, sequence: 80, event_type: "assistant_message_canonical", metadata: { inbox_preview: 1 } };
  expect(await recoverAnswer("account", "m", { ...page, spine: [canonical] }, [], undefined, read)).toBeUndefined();
});

it("checks both message field copies before attesting a saved body", async () => {
  const full = { ...raw, bubble_id: "bubble", revision: 3, success: true };
  const read = { page: vi.fn(), body: vi.fn(), current: () => true };
  const recover = (event: typeof raw) => recoverAnswer("account", "m", { ...suffix, events: [event] },
    [storedToStream(event)!], previous, read);
  expect((await recover(full))?.observation.action).toBe("complete");
  for (const patch of [{ bubble_id: "other" }, { revision: 1 }, { success: false }, { completion_evidence: "bad" }]) {
    expect(await recover({ ...full, metadata: { ...raw.metadata, ...patch } })).toBeUndefined();
  }
  const interrupted = { ...full, completion_evidence: { classification_source: "partial_turn_interrupted" } };
  expect(storedToStream(interrupted)?.data.partial).toBe(true);
  expect((await recover(interrupted))?.observation.action).toBe("retry");
});
