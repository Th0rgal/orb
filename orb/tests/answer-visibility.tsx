import { createSignal } from "solid-js";
import { render } from "solid-js/web";
import { observeAnswer } from "../src/answerRecovery";
import { projectAnswerFrame } from "../src/answerVisibility";
import { storedToStream } from "../src/stream";
import { buildTranscript, Transcript } from "../src/Transcript";
import { page, raw, ref } from "./answerFixture";
import "../src/styles.css";

const open = {};
const preview = { ...raw, metadata: { ...raw.metadata, inbox_preview: true } };
const body = storedToStream(raw)!;
const replacement = storedToStream(preview)!;
const prior = observeAnswer("account", "m", page, []);
const suffix = { ...page, events: [raw], recovery: { ...ref, after: "84", through: "94" }, page_max_seq: 94 };
const observation = observeAnswer("account", "m", suffix, [body], { cursor: 84, answerObservation: prior });
const stream = [body];
const { items, onTextRow, visible } = projectAnswerFrame(open, observation, stream);
const live = [{ type: "text_delta" as const, data: { content: "Saving" } }];
const changed = storedToStream({ ...preview, content: "Short" })!;
const matched = [{ ...live[0], storedId: body.storedId }];
const snapshots = {
  matched: { stream: matched, items: buildTranscript(matched) },
  changed: { stream: [changed], items: buildTranscript([changed]) },
  live: { stream: live, items: buildTranscript(live) },
  final: { stream, items },
  preview: { stream: [replacement], items: buildTranscript([replacement]) },
};
const initial = location.search === "?matched" ? snapshots.matched :
  location.search === "?live" ? snapshots.live :
  location.search === "?preview" ? snapshots.preview : snapshots.final;
const [current, setCurrent] = createSignal(initial);
const [attached, setAttached] = createSignal(location.search !== "?late");
render(() => <Transcript items={current().items} onTextRow={attached() ? onTextRow : undefined} />, document.getElementById("root")!);

Object.assign(window, {
  attach: (value: boolean) => setAttached(value),
  original: () => items[0].kind === "text" ? items[0].text : undefined,
  publish: (stage: keyof typeof snapshots) => setCurrent(snapshots[stage]),
  sample() {
    const frame = { active: true, open, observation, ...current() };
    return {
      exact: visible!(frame),
      switched: visible!({ ...frame, open: {} }),
      restored: visible!({ ...frame, observation: structuredClone(observation) }),
      reused: visible!({ ...frame, items: structuredClone(items) }),
      replaced: visible!({ ...frame, stream: [replacement] }),
      duplicate: visible!({ ...frame, stream: [body, replacement] }),
      inactive: visible!({ ...frame, active: false }),
      preview: !!projectAnswerFrame(open, observation, [replacement]).visible,
    };
  },
});
