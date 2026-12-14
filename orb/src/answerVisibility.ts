import { onCleanup } from "solid-js";
import type { AnswerObservation } from "./answerRecovery";
import type { StreamEvent } from "./stream";
import { buildTranscript, type StreamItem } from "./transcriptModel";

// Only the caller knows which foreground navigation still owns the frame.
// Always use the current snapshot, including live replacements, at sample time.
type Frame = {
  open: object;
  active: boolean;
  observation?: AnswerObservation;
  stream: readonly StreamEvent[];
  items: readonly StreamItem[];
};

function unique<T extends { sequence?: number }>(rows: readonly T[], seq: number) {
  let match: T | undefined;
  for (const row of rows) if (row.sequence === seq) {
    if (match) return;
    match = row;
  }
  return match;
}

// Project once from the same immutable stream checked by observeAnswer.
// No persisted token, DOM marker, collection, polling or automatic activation.
export function projectAnswerFrame(open: object, observation: AnswerObservation | undefined,
                                   stream: StreamEvent[], session?: string) {
  const items = buildTranscript(stream, session);
  const body = observation?.action === "complete" ? observation.body : undefined;
  const seq = body?.sequence;
  if (!body || seq === undefined || unique(stream, seq) !== body) return { items };
  const item = unique(items.filter(row => row.kind === "text"), seq);
  const text = body.data.content;
  if (!item || item.live || item.text !== text || !text) return { items };
  const key = item.key;
  const scope = observation?.scope;

  // The keyed store can keep the same proxy and DOM node across updates.
  // Match the exact projection in the current input, then the live display
  // fields. Never treat a matching key or copied text as source evidence.
  let node: HTMLElement | undefined;
  const onTextRow = (rendered: Extract<StreamItem, {kind: "text"}>, row: unknown, input: StreamItem[]) => {
    if (!(row instanceof HTMLElement) || rendered.key !== key || rendered.live ||
        rendered.sequence !== seq || rendered.text !== text || !input.includes(item)) return;
    node = row;
    onCleanup(() => { if (node === row) node = undefined; });
  };
  const visible = (frame: Frame): boolean => {
    if (!node || !frame.active || frame.open !== open || frame.observation !== observation ||
        !scope || frame.observation?.scope !== scope || frame.observation.body !== body ||
        frame.observation.action !== "complete" || unique(frame.stream, seq) !== body ||
        body.data.content !== text || unique(frame.items.filter(row => row.kind === "text"), seq) !== item ||
        item.key !== key || item.text !== text || item.live || item.sequence !== seq) return false;

    const doc = node.ownerDocument;
    if (!node.isConnected || doc.visibilityState !== "visible" || !node.matches(".st-text") ||
        node.dataset.messageKey !== key) return false;
    const md = node.querySelector<HTMLElement>(":scope > .md");
    if (!md || md.textContent !== text || md.innerText !== text) return false;
    // The center of a wide row can be blank even if all the text is occluded.
    // Only certify a single plain text run, sampling each of its wrapped lines.
    const walker = doc.createTreeWalker(md, NodeFilter.SHOW_TEXT);
    const run = walker.nextNode();
    const parent = run?.parentElement;
    if (!run || walker.nextNode() || !parent?.checkVisibility?.({
      opacityProperty: true, visibilityProperty: true,
    })) return false;
    const range = doc.createRange();
    range.selectNodeContents(run);
    const rects = Array.from(range.getClientRects());
    const view = doc.documentElement;
    // Range geometry alone ignores scrollport clipping. Include the edges
    // and corners in hit testing, without sampling a neighbouring line.
    const probes = (start: number, size: number) => {
      const inset = Math.min(1, size / 2);
      return [start + inset, start + size / 2, start + size - inset];
    };
    return rects.length > 0 && rects.every(rect => rect.width > 0 && rect.height > 0 &&
      rect.left >= 0 && rect.top >= 0 && rect.right <= view.clientWidth && rect.bottom <= view.clientHeight &&
      probes(rect.left, rect.width).every(x => probes(rect.top, rect.height).every(y =>
        parent.contains(doc.elementFromPoint(x, y)))));
  };
  return { items, onTextRow, visible };
}
