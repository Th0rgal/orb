import { confirmedGoalAnswer } from "./remoteGoal";
import { shallowEqual } from "./poll";
import { isFailedStatus, statusSummary } from "./missionStatus";
import type { DraftImage } from "./imageAttachments";
import { deferredMessages } from "./deferredMessages";
import {
  orbKernelScratchSliceStep,
  orbWireTranscriptSliceStep,
} from "./orbKernel";
import { projectTranscriptCounts } from "./clientCore";
import { isTerminalOrStoppedStatus } from "./clientProjectionMerge";
import { parseAccountAction, type AccountAction } from "./accountAction";
import { isCancellationRequestedNotice, isGeneratedRemoteJobStatus, transientNoticeNodeId, type StreamEvent } from "./stream";

export type StreamItem =
  | { kind: "user"; key: string; text: string; images?: DraftImage[]; messageId?: string; eventId?: string; sequence?: number; source?: string; presentation?: string; origin?: string; delaySeconds?: number; senderUsername?: string; queued?: boolean; attached?: boolean; receipt?: boolean; /** Server time the message was stored (ISO), when known. */ at?: string }
  /** `thoughtId`: one thought that grows. `joined`: rebuilt from pieces older Core stored as rows. */
  | { kind: "think"; key: string; text: string; done: boolean; thoughtId?: string; joined?: true }
  | { kind: "text"; key: string; text: string; live: boolean; goalMarkedText?: string; eventId?: string; sequence?: number; /** When the turn this text closes completed (ISO), when known. */ at?: string; /** The producer's one bubble for a whole response (text_delta_latest), across tool boundaries: it holds the answer, never only narration. */ cumulative?: boolean }
  | { kind: "error"; key: string; text: string; terminal?: boolean; cancelled?: boolean; title?: string; /** Account the owner must verify (Core's `account_action`). */ accountAction?: AccountAction }
  | {
      kind: "tool";
      key: string;
      callId: string;
      name: string;
      args: unknown;
      result?: unknown;
      done: boolean;
      sequence?: number;
      unresolved?: boolean;
      /** Core shortened the args or result (`max_payload`); the full call loads on expand. */
      truncated?: boolean;
    };


const str = (v: unknown): string => typeof v === "string" ? v : v == null ? "" : String(v);
const reducers = new Map<string, TranscriptReducer[]>();
const anonymous = new WeakMap<StreamItem[], TranscriptReducer>();
const supersededTransient = new WeakSet<StreamItem>();
const EMPTY_TRANSCRIPT_SLICE: Uint8Array<ArrayBufferLike> = new Uint8Array(0);
const TRANSCRIPT_EVENT_ENCODER = new TextEncoder();

const normErr = (s: string) =>
  s
    .trim()
    .replace(/\\u201[89]/gi, "'")
    .replace(/[\u2018\u2019`'"\u201C\u201D]/g, "'")
    .replace(/[.!]+$/, "")
    .replace(/\s+/g, " ")
    .toLowerCase();
const isRawTechnicalError = (s: string) => {
  const t = s.trim();
  return t.length > 260 || /(?:^\s*[{[]|\\n|\n|Traceback|Internal error|statvfs:)/.test(t);
};
const isDaybreakHardwareKeyText = (s: string) =>
  /approved for daybreak(?:\s+(?:blue|red))?[\s\S]*?hardware key|not authenticated with (?:one of )?your authorized hardware keys?|re-authenticate with your hardware key/i.test(s);
export function similarErrorText(a: string, b: string): boolean {
  const na = normErr(a), nb = normErr(b);
  if (!na || !nb) return false;
  if (na === nb) return true;
  if (isDaybreakHardwareKeyText(a) && isDaybreakHardwareKeyText(b)) return true;
  const [shorter, longer] = na.length <= nb.length ? [na, nb] : [nb, na];
  return shorter.length >= 12 && longer.includes(shorter);
}

function sameTimeline(a: readonly StreamItem[], b: readonly StreamItem[]): boolean {
  if (a === b) return true;
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i]?.key !== b[i]?.key || a[i]?.kind !== b[i]?.kind) return false;
  }
  return true;
}

/** The producer owns text_delta_latest for an entire assistant response,
 * including tool boundaries. Other text_op bubbles have independent identities.
 * Offsets are Rust Unicode scalar indices, not JavaScript UTF-16 offsets. */
export class TranscriptReducer {
  items: StreamItem[] = [];
  private users = new Map<string, number>();
  private tools = new Map<string, number>();
  private bubbles = new Map<string, number>();
  private seen = new Set<string>();
  private seq = new Map<string, number>();
  private foldSeq = new Map<string, bigint>();
  private foldEntries = 0;
  private revisions = new Map<string, number>();
  /** Index of the last delivered (not queued) user message, or -1. */
  private lastUser = -1;
  /** Antigravity bubble ids, kept in transcript order as they are placed. */
  private native: string[] = [];
  private lastFinal: number | undefined;
  /** Text of the turn-wide bubble when the last turn closed. */
  private carried: string | undefined;
  /** Prefix of a closed turn that Core's live text buffer still prepends. */
  private glued = new Map<string, string>();
  /** Suppressed replayed live text accumulated against lastFinal across suffix inserts. */
  private suppressedFinalPrefix = "";
  /** The pieces behind each `joined` thought, by row key and log sequence. */
  private pieces = new Map<string, { sequence: number; text: string }[]>();
  private identity?: string;
  private key(kind: string) {
    const base = kind + ":" + this.identity;
    if (!this.identity?.startsWith("local:")) return base;
    let key = base, n = 1;
    while (this.items.some(item => item.key === key)) key = base + ":" + n++;
    return key;
  }
  clone(): TranscriptReducer {
    const copy = new TranscriptReducer();
    copy.items = this.items.slice();
    copy.users = new Map(this.users);
    copy.tools = new Map(this.tools);
    copy.bubbles = new Map(this.bubbles);
    copy.seen = new Set(this.seen);
    copy.seq = new Map(this.seq);
    copy.foldSeq = new Map(this.foldSeq);
    copy.foldEntries = this.foldEntries;
    copy.revisions = new Map(this.revisions);
    copy.lastUser = this.lastUser;
    copy.native = this.native.slice();
    copy.lastFinal = this.lastFinal;
    copy.carried = this.carried;
    copy.glued = new Map(this.glued);
    copy.suppressedFinalPrefix = this.suppressedFinalPrefix;
    copy.pieces = new Map(this.pieces);
    copy.identity = this.identity;
    return copy;
  }
  reindexFromItems(items: StreamItem[]): TranscriptReducer {
    const copy = new TranscriptReducer();
    copy.items = items.slice();
    for (let i = 0; i < copy.items.length; i++) {
      const item = copy.items[i];
      if (item.kind === "user") {
        if (item.messageId) copy.users.set(item.messageId, i);
        else if (item.sequence !== undefined) copy.seen.add(`user:${item.sequence}:${Boolean(item.queued)}`);
        if (!item.queued) {
          copy.lastUser = i;
          copy.bubbles.clear();
          copy.native = [];
          copy.lastFinal = undefined;
        }
      } else if (item.kind === "tool") {
        copy.tools.set(item.callId, i);
        if (item.sequence !== undefined) copy.seen.add(`stored:${item.sequence}:tool_call`);
      } else if (item.kind === "text") {
        if (item.eventId) copy.seen.add(`assistant_message:${item.eventId}`);
        else if (item.sequence !== undefined) copy.seen.add(`stored:${item.sequence}:assistant_message`);
        if (item.key.startsWith("text:antigravity:") || item.key.startsWith("text:opencode:")) {
          const bubble = item.key.slice(5);
          if (item.live) {
            copy.bubbles.set(bubble, i);
            copy.native.push(bubble);
          }
        } else if (item.live && item.cumulative) {
          copy.bubbles.set("text_delta_latest", i);
        } else if (!item.live) {
          copy.lastFinal = i;
        }
      }
    }
    copy.foldEntries = copy.items.length;
    return copy;
  }
  private put(index: number, item: StreamItem) { this.items[index] = item; }
  private placeText(bubble:string,item:Extract<StreamItem,{kind:'text'}>):number {
    let index=this.items.length;
    if(bubble.startsWith('antigravity:')) {
      const [,conversation,,step]=bubble.split(':');
      for(let i=this.lastUser+1;i<this.items.length;i++){
        const row=this.items[i];
        if(row.kind==='tool'&&row.callId.startsWith(conversation+':')&&Number(row.callId.slice(conversation.length+1))>Number(step)){index=i;break;}
      }
      item={...item,key:`text:${bubble}`};
    }else if(bubble.startsWith('opencode:')){
      // OpenCode prints a step's tool parts before its text part. Part ids
      // sort by creation time; tool ids are `<partID>:<callID>`.
      const part=bubble.slice(bubble.lastIndexOf(':')+1);
      for(let i=this.lastUser+1;i<this.items.length;i++){
        const row=this.items[i];
        if(row.kind==='tool'&&row.callId.startsWith('prt_')&&row.callId.split(':')[0]>part){index=i;break;}
      }
      item={...item,key:`text:${bubble}`};
    }
    // Appending (the common case) moves no other item.
    if(index<this.items.length){
      for(const map of [this.users,this.tools,this.bubbles])for(const [key,i] of map)if(i>=index)map.set(key,i+1);
      if(this.lastFinal!=null&&this.lastFinal>=index)this.lastFinal++;
      if(this.lastUser>=index)this.lastUser++;
    }
    this.items.splice(index,0,item);
    this.bubbles.set(bubble,index);
    if(bubble.startsWith('antigravity:')||bubble.startsWith('opencode:')){
      // Insert by position so receipts compare bubbles in transcript order.
      let at=this.native.length;
      while(at>0&&(this.bubbles.get(this.native[at-1])??-1)>index)at--;
      this.native.splice(at,0,bubble);
    }
    return index;
  }

  /** Drop one item, keeping every index the reducer holds in step. */
  removeAt(index: number) {
    this.items.splice(index, 1);
    for (const map of [this.users, this.tools, this.bubbles]) {
      for (const [key, position] of map) {
        if (position === index) map.delete(key);
        else if (position > index) map.set(key, position - 1);
      }
    }
    if (this.lastFinal != null) {
      if (this.lastFinal === index) { this.lastFinal = undefined; this.suppressedFinalPrefix = ""; }
      else if (this.lastFinal > index) this.lastFinal--;
    }
    if (this.lastUser > index) this.lastUser--;
    else if (this.lastUser === index) this.lastUser = this.items.reduce((last, item, i) => item.kind === "user" && !item.queued ? i : last, -1);
  }
  /** Some harnesses (Antigravity) re-emit a turn's last reasoning after its
   * final answer. Once the turn ends, thoughts trailing its last text move
   * before that text, so they fold with the turn's work instead of dangling
   * below the answer. Only thoughts follow that text, so no tool or user index moves. */
  private hoistTrailingThoughts() {
    let text = -1;
    for (let i = this.items.length - 1; i > this.lastUser; i--) {
      const kind = this.items[i].kind;
      if (kind === "text") { text = i; break; }
      if (kind !== "think") return;
    }
    if (text < 0 || text === this.items.length - 1) return;
    const thoughts = this.items.splice(text + 1);
    this.items.splice(text, 0, ...thoughts);
    for (const [key, i] of this.bubbles) if (i === text) this.bubbles.set(key, i + thoughts.length);
    if (this.lastFinal === text) this.lastFinal = text + thoughts.length;
  }
  private close() {
    const latest = this.bubbles.get("text_delta_latest");
    const turn = latest == null ? undefined : this.items[latest];
    if (turn?.kind === "text" && turn.text) this.carried = turn.text;
    this.glued.clear();
    for (const index of this.bubbles.values()) {
      const item = this.items[index];
      if (item?.kind === "text" && item.live) this.put(index, { ...item, live: false });
    }
    for (let i=0;i<this.items.length;i++) {
      const item=this.items[i];
      if(item.kind==='tool'&&!item.done)this.put(i,{...item,done:true,unresolved:true});
      if(item.kind==='think'&&!item.done)this.put(i,{...item,done:true});
    }
    this.bubbles.clear();
    this.native = [];
  }
  /** Core's durable copy of a cut turn's streamed text. It finalizes the
   * bubble that turn already shows (live or from its stored snapshot), even
   * when the Send now message that cut it is already placed below. */
  private settlePartial(text: string, when?: string) {
    const stamp = when ? { at: when } : {};
    const want = text.trim();
    if (!want) return;
    for (let i = this.items.length - 1; i >= 0; i--) {
      const item = this.items[i];
      if (item.kind === "user") { if (item.receipt || item.queued) continue; break; }
      if (item.kind !== "text") continue;
      const have = item.text.trim();
      if (have === want || want.startsWith(have) || have.startsWith(want)) { this.put(i, { ...item, text, live: false, ...stamp }); return; }
    }
    // Not shown yet: it precedes the optimistic message that cut it.
    let at = this.items.length;
    while (at > 0) { const row = this.items[at - 1]; if (row.kind === "user" && (row.receipt || row.queued)) at--; else break; }
    if (at < this.items.length) {
      for (const map of [this.users, this.tools, this.bubbles]) for (const [key, i] of map) if (i >= at) map.set(key, i + 1);
      if (this.lastFinal != null && this.lastFinal >= at) this.lastFinal++;
      if (this.lastUser >= at) this.lastUser++;
    }
    this.items.splice(at, 0, { kind: "text", key: this.key("text"), text, live: false, ...stamp });
  }
  apply(ev: StreamEvent) {
    // A matched preview already has its immutable answer row ID before
    // verification supplies a sequence. Mutable text snapshots, in contrast,
    // can reuse a storage ID in later turns and must keep their sequence.
    const answer = ev.type === "assistant_message";
    this.identity = answer && ev.storedId != null ? "stored:" + ev.storedId :
      ev.sequence != null ? "seq:" + ev.sequence : ev.eventId ? "event:" + ev.eventId :
      ev.storedId != null ? "stored:" + ev.storedId :
      answer && typeof ev.data.id === "string" && ev.data.id ? "event:" + ev.data.id : undefined;
    if (!this.identity) {
      let hash = 2166136261;
      for (const c of JSON.stringify(ev.data.content ?? ev.data)) hash = Math.imul(hash ^ c.charCodeAt(0), 16777619);
      this.identity = "local:" + (hash >>> 0);
    }
    const d = ev.data;
    // Status notifications are not assistant completions: do not close live text/tools.
    if (ev.type === "assistant_message" && d.success !== false && isGeneratedRemoteJobStatus({content: str(d.content), metadata: d})) return;
    if (ev.type === "error" && isCancellationRequestedNotice(str(d.message))) return;
    // A message has one identity and a monotonic queued -> delivered lifecycle.
    // Process it before event dedupe and channel sequence checks: receipt, queue
    // snapshot, stored history and SSE may arrive in any order.
    if (ev.type === "user_message") {
      const parts = deferredMessages(str(d.content), d.source, d.messages);
      if (parts) {
        for (const part of parts) this.apply({ type: "user_message", data: { ...part, queued: d.queued === true, ...(d.queued !== true && typeof d.at === "string" ? { at: d.at } : {}) } });
        return;
      }
      const messageId = typeof d.client_message_id === "string" && d.client_message_id.length > 0 ? d.client_message_id : typeof d.id === "string" ? d.id : ev.eventId;
      const queued = d.queued === true;
      const source = typeof d.source === "string" ? d.source : undefined;
      const presentation = {
        ...(typeof d.presentation === "string" ? { presentation: d.presentation } : {}),
        ...(typeof d.origin === "string" ? { origin: d.origin } : {}),
        ...(typeof d.delay_seconds === "number" ? { delaySeconds: d.delay_seconds } : {}),
      };
      if (!messageId && ev.sequence != null) {
        const legacyIdentity = `user:${ev.sequence}:${queued}`;
        if (this.seen.has(legacyIdentity)) return;
        this.seen.add(legacyIdentity);
      }
      const index = messageId ? this.users.get(messageId) : undefined;
      const previous = index == null ? undefined : this.items[index];
      const senderUsername = typeof d.sender_username === "string" && d.sender_username.trim() ? d.sender_username.trim() : undefined;
      if (previous?.kind === "user" && index != null) {
        if (previous.queued && queued) {
          const text = str(d.content) || previous.text;
          const nextSource = source ?? previous.source;
          const nextSender = senderUsername ?? previous.senderUsername;
          if (presentation.presentation || text !== previous.text || nextSource !== previous.source || nextSender !== previous.senderUsername) {
            this.put(index, { ...previous, ...presentation, text, source: nextSource, ...(nextSender ? { senderUsername: nextSender } : {}) });
          }
          return;
        }
        if (presentation.presentation && !previous.presentation || (source && source !== previous.source) || (senderUsername && senderUsername !== previous.senderUsername)) {
          this.put(index, {
            ...previous, ...presentation,
            ...(source ? { source } : {}),
            ...(senderUsername ? { senderUsername } : {}),
          });
        }
        if (!previous.queued || queued) {
          const nextAt = !queued && typeof d.at === "string" ? d.at : previous.at;
          if ((previous.receipt && d.receipt !== true) || nextAt !== previous.at || (senderUsername && senderUsername !== previous.senderUsername)) {
            this.put(index, { ...previous, ...presentation, source: source ?? previous.source, ...(senderUsername || previous.senderUsername ? { senderUsername: senderUsername ?? previous.senderUsername } : {}), text: str(d.content) || previous.text, ...(previous.receipt && d.receipt !== true ? { receipt: false } : {}), ...(nextAt ? { at: nextAt } : {}) });
          }
          return;
        }
        this.close(); this.lastFinal = undefined; this.suppressedFinalPrefix = "";
        // A queued row may precede text that arrived while it was waiting.
        // Delivery places it after that response without changing its identity.
        this.items.splice(index, 1);
        for (const map of [this.users, this.tools, this.bubbles]) {
          for (const [key, position] of map) if (position > index) map.set(key, position - 1);
        }
        if (this.lastFinal != null && this.lastFinal > index) this.lastFinal--;
        this.lastUser = this.items.length;
        this.users.set(messageId!, this.items.length);
        this.items.push({ ...previous, ...presentation, source: source ?? previous.source, ...(senderUsername || previous.senderUsername ? { senderUsername: senderUsername ?? previous.senderUsername } : {}), text: str(d.content) || previous.text, queued: false, receipt: d.receipt === true, ...(ev.sequence != null ? { sequence: ev.sequence } : {}), at: typeof d.at === "string" ? d.at : undefined });
        return;
      }
      if (!queued) { this.close(); this.lastFinal = undefined; this.suppressedFinalPrefix = ""; }
      if (messageId) this.users.set(messageId, this.items.length);
      if (!queued) this.lastUser = this.items.length;
      this.items.push({ kind: "user", ...presentation, key: messageId ? `user:client:${messageId}` : this.key("user"), text: str(d.content), messageId, eventId: messageId, ...(ev.sequence != null ? { sequence: ev.sequence } : {}), source, ...(senderUsername ? { senderUsername } : {}), queued, attached: d.attached === true, receipt: d.receipt === true, ...(!queued && typeof d.at === "string" ? { at: d.at } : {}) });
      return;
    }
    const id = ev.eventId ?? (typeof d.id === "string" ? d.id : undefined);
    const identity = ev.type === "text_delta" && ev.sequence != null ? `text-revision:${ev.sequence}` : d.canonical === true && ev.sequence != null ? `canonical:${ev.sequence}` : id ? `${ev.type}:${id}` : ev.sequence != null ? `stored:${ev.sequence}:${ev.type}` : undefined;
    if (identity && this.seen.has(identity)) return;
    if (identity) this.seen.add(identity);
    const bubble = str(d.bubble_id) || "text_delta_latest";
    const channel = `${ev.type}:${bubble}`;
    if (ev.sequence != null) {
      if (ev.sequence < (this.seq.get(channel) ?? -1)) return;
      this.seq.set(channel, ev.sequence);
    }
    const last = this.items.at(-1);
    const foldAction = ev.type === "thinking" ? 4
      : ev.type === "text_delta" || ev.type === "text_op" ? 5
      : ev.type === "tool_call" ? 6
      : ev.type === "tool_result" ? 7
      : ev.type === "assistant_message" ? 9
      : ev.type === "error" ? 10 : 8;
    const prevFoldSeq = this.foldSeq.get(channel) ?? 0n;
    const nextFoldSeq = prevFoldSeq + 1n;
    const thinkingOpen = last?.kind === "think" && !last.done;
    const isReplayFromLog = ev.storedId !== undefined;
    const projectedCounts = projectTranscriptCounts(
      this.users.size,
      this.tools.size,
      thinkingOpen,
      isReplayFromLog,
    );
    if (!projectedCounts) return;
    const eventBytes = TRANSCRIPT_EVENT_ENCODER.encode(identity ?? channel);
    const scratch = orbKernelScratchSliceStep(eventBytes.byteLength);
    if (eventBytes.byteLength > 0) {
      scratch.inView.set(eventBytes);
    }
    const sliceRes = orbWireTranscriptSliceStep({
      inEvent: eventBytes.byteLength > 0 ? scratch.inView : EMPTY_TRANSCRIPT_SLICE,
      outBuf: scratch.outView,
      inPtr: eventBytes.byteLength === 0 ? 0 : scratch.inOffset,
      outPtr: scratch.outOffset,
      lastAppliedSeq: prevFoldSeq,
      incomingSeq: nextFoldSeq,
      entryCount: this.foldEntries,
      thinkingOpen,
      normalizedAction: foldAction,
      isReplayFromLog,
    });
    if (sliceRes.status !== 0 || !sliceRes.verdict || !sliceRes.verdict.admitted) return;
    this.foldSeq.set(channel, nextFoldSeq);
    this.foldEntries = sliceRes.verdict.nextEntryCount;
    if (sliceRes.verdict.closedPreviousThinking && thinkingOpen && last?.kind === "think") this.put(this.items.length - 1, { ...last, done: true });
    if (ev.type === "text_delta" || ev.type === "text_op" || ev.type === "thinking" || ev.type === "tool_call" || ev.type === "tool_result" || (ev.type === "assistant_message" && d.success !== false)) {
      for (let i = this.lastUser + 1; i < this.items.length; i++) {
        const row = this.items[i];
        if (row.kind === "error" && !row.terminal && transientNoticeNodeId(row.text) && !supersededTransient.has(row)) {
          const marked = { ...row };
          supersededTransient.add(marked);
          this.put(i, marked);
        }
      }
    }
    switch (ev.type) {
      case "text_delta":
      case "text_op": {
        let index = this.bubbles.get(bubble);
        const final = this.lastFinal == null ? undefined : this.items[this.lastFinal];
        if (final?.kind === "text" && this.lastFinal! > this.lastUser &&
            (ev.sequence == null || (final.sequence != null && ev.sequence <= final.sequence))) return;
        // A bubble from before the latest delivered user message belongs to an
        // earlier turn. Core reuses one text id per mission, so without this the
        // next turn's text was appended to the previous turn's reply.
        if (index != null && index < this.lastUser) { this.bubbles.delete(bubble); this.revisions.delete(bubble); index = undefined; }
        const previous = index == null ? undefined : this.items[index];
        if (previous?.kind === "text" && !previous.live) return;
        let text = previous?.kind === "text" ? previous.text : "";
        let live = previous?.kind === "text" ? previous.live : true;
        let snapshot: string | undefined;
        let replacedLength: number | undefined;
        const hadSuppressedPrefix = index == null && bubble === "text_delta_latest" && this.lastFinal != null && this.suppressedFinalPrefix.length > 0;
        if (hadSuppressedPrefix && text === "") text = this.suppressedFinalPrefix;
        if (ev.type === "text_delta") {
          const next = str(d.content);
          if (d.mode === "delta") {
            text += next;
            live = true;
          } else {
            snapshot = next;
            text = next;
            live = true;
          }
        } else {
          // Positions count code points. Almost every op appends, which needs
          // no per-character copy of the bubble: on a long reply that copy
          // took the reducer to half a second per batch.
          let chars: string[] | undefined;
          const length = () => { chars ??= Array.from(text); return chars.length; };
          const splice = (start: number, remove: number, insert: string) => {
            chars ??= Array.from(text);
            chars.splice(Math.max(0, start), Math.max(0, remove), insert);
            text = chars.join("");
            chars = undefined;
          };
          for (const op of (Array.isArray(d.ops) ? d.ops : []) as Record<string, unknown>[]) {
            if (op.type === "snapshot") {
              const revision = Number(op.revision);
              if (!Number.isFinite(revision) || revision <= (this.revisions.get(bubble) ?? -1)) return;
              this.revisions.set(bubble, revision);
              text = str(op.text); chars = undefined; snapshot = text;
            } else if (op.type === "insert") {
              // This synthetic bubble carries a full snapshot even on reconnect,
              // when a fresh producer buffer emits insert(0, accumulated_text).
              if (bubble === "text_delta_latest" && op.pos === 0) { snapshot = str(op.text); text = snapshot; chars = undefined; }
              // UTF-16 length bounds the code-point count, so this needs no scan.
              else if (typeof op.pos !== "number" || op.pos >= text.length || op.pos >= length()) { text += str(op.text); chars = undefined; }
              else splice(op.pos, 0, str(op.text));
            } else if (op.type === "replace") {
              const range = Array.isArray(op.range) ? op.range as number[] : [0, length()];
              if (bubble === "text_delta_latest" && range[0] === 0) { snapshot = str(op.text); text = snapshot; chars = undefined; replacedLength = range[1]; }
              else splice(range[0], range[1] - range[0], str(op.text));
            } else if (op.type === "finalize") live = false;
          }
        }
        if (ev.type === "text_op" && bubble === "text_delta_latest" && snapshot != null) {
          // A live buffer that outlived a cut turn replaces that whole turn's
          // text with `old turn + new reply`. The new turn starts its own
          // bubble; strip the closed turn's text, for every snapshot of it.
          const carried = this.carried;
          if (index == null && carried && replacedLength === Array.from(carried).length && snapshot.length > carried.length && snapshot.startsWith(carried)) this.glued.set(bubble, carried);
          const prefix = this.glued.get(bubble);
          if (prefix && snapshot.startsWith(prefix)) { snapshot = snapshot.slice(prefix.length); text = snapshot; }
        }
        if (index == null && bubble === "text_delta_latest" && this.lastFinal != null) {
          const finalized = this.items[this.lastFinal];
          const candidate = snapshot ?? (hadSuppressedPrefix ? text : undefined);
          if (finalized?.kind === "text" && !finalized.live && candidate != null && (finalized.goalMarkedText ?? finalized.text).startsWith(candidate)) {
            // Recovery may replay an unsequenced live prefix (or incremental
            // suffix inserts) after its durable final. A delivered user turn
            // resets lastFinal, so new replies with identical text remain independent.
            this.suppressedFinalPrefix = live ? candidate : "";
            return;
          }
          this.suppressedFinalPrefix = "";
        }
        if (index == null) {
          if (!text) return;
          index=this.placeText(bubble,{kind:"text",key:this.key("text"),text,live,...(bubble==="text_delta_latest"?{cumulative:true}:{}),...(typeof d.at==="string"?{at:d.at}:{})});
        } else if (previous?.kind === "text" && (previous.text !== text || previous.live !== live)) this.put(index,{...previous,text,live,...(typeof d.at==="string"?{at:d.at}:{})});
        return;
      }
      case "goal_status": {
        if (d.status !== "complete" || d.reason !== "remote_goal_complete") return;
        const index = completedGoalAnswerIndex(this.items);
        if (index !== undefined) this.put(index, projectGoalAnswer(this.items[index]));
        return;
      }
      case "assistant_message": {
        const text=str(d.content);
        const finalBubble=str(d.bubble_id)||"text_delta_latest";
        if(d.canonical===true){
          if(typeof d.revision === 'number') {
            if(d.revision < (this.revisions.get(finalBubble) ?? -1)) return;
            this.revisions.set(finalBubble,d.revision);
          }
          // Canonical rows finalize one identified bubble; other native bubbles
          // must remain distinct. Keep it available for the turn's final event.
          const index=this.bubbles.get(finalBubble) ?? (finalBubble==="text_delta_latest" ? this.lastFinal : undefined);
          const previous=index==null ? undefined : this.items[index];
          const stamp={...(typeof d.at==="string"?{at:d.at}:{}),...(id?{eventId:id}:{}),...(ev.sequence!=null?{sequence:ev.sequence}:{})};
          if(previous?.kind==="text"&&index!=null){this.put(index,{...previous,text:text||previous.text,live:false,...stamp});this.bubbles.set(finalBubble,index);}
          else if(text){this.placeText(finalBubble,{kind:"text",key:this.key("text"),text,live:false,...stamp});}
          return;
        }
        if(d.partial===true&&d.success!==false){this.settlePartial(text,typeof d.at==="string"?d.at:undefined);return;}
        const index=this.bubbles.get(finalBubble);
        const previous=index == null ? undefined : this.items[index];
        const native = this.native.map(id=>this.items[this.bubbles.get(id) ?? -1]).filter((i):i is Extract<StreamItem,{kind:'text'}>=>i?.kind==='text');
        const trimmed = text.trim();
        const isNativeReceipt = native.length > 0 && (trimmed === native.map(i=>i.text).join('').trim() || trimmed === native.at(-1)!.text.trim());
        // close() forgets the native bubbles, so find the receipt's row first.
        const nativeLast = isNativeReceipt ? this.bubbles.get(this.native.at(-1)!) : undefined;
        this.close();
        if(d.success===false){
          const evidence=d.completion_evidence as {terminal_reason?:string}|undefined;
          const reason=evidence?.terminal_reason?.toLowerCase();
          const interruption=reason==="cancelled"||reason==="server_shutdown"||reason==="stalled";
          if(interruption){
            // Cancellation preserves partial prose; it is not the error reason.
            if(previous?.kind==="text"&&index!=null)this.put(index,{...previous,text:text||previous.text,live:false});
            else if(text&&!isNativeReceipt)this.items.push({kind:"text",key:this.key("text"),text,live:false});
          }
          const prefix=native.at(-1)?.text.trim();
          const detail=interruption
            ? reason==="stalled"?"Core stopped this execution after no progress was detected. Resume to inspect existing work and continue."
              : reason==="server_shutdown"?"The backend restarted during this run. The conversation is preserved."
              : "The execution was interrupted before completion. Resume to continue from the saved conversation."
            : prefix&&trimmed.startsWith(prefix)&&trimmed.length>prefix.length?trimmed.slice(prefix.length).trim():text||"Mission failed";
          const nextError:Extract<StreamItem,{kind:"error"}>={kind:"error",key:this.key("error"),text:detail,terminal:true,cancelled:!interruption&&text.trim().toLowerCase()==="cancelled",...(interruption?{title:"Mission interrupted"}:{})};
          const matching:number[]=[];
          for(let i=this.lastUser+1;i<this.items.length;i++){
            const row=this.items[i];
            if(row.kind==="error"&&(!!row.terminal||similarErrorText(row.text,detail)))matching.push(i);
          }
          if(matching.length>0){
            const keep=matching[0];
            const prev=this.items[keep] as Extract<StreamItem,{kind:"error"}>;
            this.put(keep,{...nextError,key:prev.key,...(prev.accountAction?{accountAction:prev.accountAction}:{})});
            for(let j=matching.length-1;j>=1;j--)this.removeAt(matching[j]);
          }else{
            this.items.push(nextError);
          }
          return;
        }
        const at={...(typeof d.at==="string"?{at:d.at}:{}),...(id?{eventId:id}:{}),...(ev.sequence!=null?{sequence:ev.sequence}:{})};
        if(!isNativeReceipt && /^Remote (?:node '[^']+'|\w+) job [0-9a-f-]{36} (?:on node '[^']+' )?finished without assistant text/i.test(trimmed)){
          const hasPriorText = (previous?.kind === "text" && !!previous.text.trim()) || this.items.slice(this.lastUser + 1).some(row => row.kind === "text" && !!row.text.trim());
          if (!hasPriorText) {
            this.items.push({ kind: "error", key: this.key("error"), text: trimmed, terminal: true });
          }
          this.hoistTrailingThoughts();
          return;
        }
        if(!isNativeReceipt){
          const prior = this.lastFinal != null && this.lastFinal > this.lastUser ? this.items[this.lastFinal] : undefined;
          // Completion can settle cumulative prose before the tools following it.
          // Only an unreceipted row can match across that boundary.
          const prevFinal = this.lastFinal === this.items.length - 1 ||
            (prior?.kind === "text" && prior.cumulative && !prior.eventId && prior.sequence == null)
            ? prior : undefined;
          if (previous?.kind === "text" && index != null) {
            // A spine renders the receipt alone. Replaying the same answer
            // with preceding narration must produce the same keyed row.
            const key = previous.cumulative && !this.identity.startsWith("local:")
              ? this.key("text") : previous.key;
            this.put(index, { ...previous, key, text: text || previous.text, live: false, ...at });
            this.lastFinal = index;
            this.suppressedFinalPrefix = "";
          }
          else if(prevFinal?.kind === "text" && !prevFinal.live && trimmed && prevFinal.text.trim() === trimmed){this.put(this.lastFinal!,{...prevFinal,...at});this.suppressedFinalPrefix="";}
          else if(text){this.lastFinal=this.items.length;this.suppressedFinalPrefix="";this.items.push({kind:"text",key:this.key("text"),text,live:false,...at});}
        } else if (nativeLast != null) {
          const row = this.items[nativeLast];
          if (row?.kind === "text") {
            this.lastFinal = nativeLast;
            this.put(nativeLast, { ...row, ...at });
          }
        }
        // Settle the turn's shape only after the final text is in place.
        this.hoistTrailingThoughts();
        return;
      }
      case "thinking": {
        const text=str(d.content),done=d.done===true,want=text.trim();
        const at=this.items.length-1,tail=this.items[at];
        const thoughtId=str(d.thought_id);
        if(thoughtId){
          if(!want)return;
          let index=at;
          while(index>=0){const row=this.items[index];if(row.kind==="think"&&row.thoughtId===thoughtId)break;index--;}
          const row=this.items[index];
          // A later read can only add to a thought: a shortened copy never replaces the full one.
          if(row?.kind==="think")this.put(index,{...row,text:text.length>row.text.length?text:row.text,done:row.done||done});
          else{
            if(tail?.kind==="think"&&!tail.done)this.put(at,{...tail,done:true});
            this.items.push({kind:"think",key:`think:${thoughtId}`,text,done,thoughtId});
          }
          return;
        }
        if(d.fragment===true&&text){
          const end=ev.sequence??Number.MAX_SAFE_INTEGER;
          const from=typeof d.from_sequence==="number"?d.from_sequence:end;
          if(tail?.kind==="think"&&tail.joined){
            // A page can repeat pieces already joined here, merged into one row that says where it starts.
            // The key names the first piece, which is all that is left after a restore from disk.
            const known=this.pieces.get(tail.key)??[{sequence:Number(tail.key.slice("think:seq:".length))||0,text:tail.text}];
            const kept=known.filter(piece=>piece.sequence<from);
            const covered=known.slice(kept.length).reduce((n,piece)=>n+piece.text.length,0);
            // A shortened copy never replaces pieces that say more.
            if(covered>text.length)return;
            const pieces=[...kept,{sequence:from,text}];
            this.pieces.set(tail.key,pieces);
            this.put(at,{...tail,text:pieces.map(piece=>piece.text).join(""),done});
          }else{
            if(tail?.kind==="think"&&!tail.done)this.put(at,{...tail,done:true});
            const key=`think:seq:${from}`;
            this.pieces.set(key,[{sequence:from,text}]);
            this.items.push({kind:"think",key,text,done,joined:true});
          }
          return;
        }
        const liveLast=last?.kind==="think"&&!last.done;
        // Empty or closing reasoning carries nothing to show.
        if(!want){if(liveLast&&done)this.removeAt(this.items.length-1);return;}
        // A replay of a thought this turn already shows (Antigravity repeats
        // its last summary around tool calls and after the final answer).
        const seen=(from:number,to:number)=>{for(let i=from;i<to;i++){const row=this.items[i];if(row.kind==="think"&&row.done&&row.text.trim()===want)return true;}return false;};
        if(liveLast){
          if(done&&seen(this.lastUser+1,this.items.length-1))this.removeAt(this.items.length-1);
          else this.put(this.items.length-1,{...last,text,done});
        }
        else if(!seen(this.lastUser+1,this.items.length))this.items.push({kind:"think",key:this.key("think"),text,done});
        return;
      }
      case "tool_call":
      case "tool_result": {
        const callId = str(d.tool_call_id ?? d.id) || (ev.eventId ?? (ev.sequence != null ? `seq:${ev.sequence}` : ""));
        const index = this.tools.get(callId);
        // A result often carries no name. "tool" is a placeholder, never a better one.
        const named = str(d.name ?? d.tool_name ?? d.label);
        const name = named === "tool" ? "" : named;
        // A finished call whose id comes back is a new call: OpenCode history
        // from before Core made its ids unique reused `call_0` per response.
        // A re-emitted call (Antigravity repeats some) carries the same arguments;
        // late arguments for a row its result created have none to compare.
        const prior=index==null?undefined:this.items[index];
        const reused=ev.type==="tool_call"&&prior?.kind==="tool"&&prior.done&&prior.args!=null&&JSON.stringify(prior.args)!==JSON.stringify(d.args??null);
        const trunc = d.truncated === true ? { truncated: true } : undefined;
        if(index!=null&&!reused){
          const old=this.items[index];
          if(old.kind==="tool"&&ev.type==="tool_result")this.put(index,{...old,name:name||old.name,result:d.result,done:true,unresolved:false,...trunc});
          else if(old.kind==="tool"&&ev.type==="tool_call")this.put(index,{...old,name:name||old.name,args:d.args??old.args,...trunc});
          return;
        }
        this.tools.set(callId,this.items.length);
        const key = !callId ? this.key("tool") : reused
          ? `tool:${callId}:reuse:${this.items.filter(row => row.kind === "tool" && row.callId === callId).length}`
          : `tool:${callId}`;
        this.items.push({kind:"tool",key,callId,name:name||"tool",args:d.args??null,...(ev.type==="tool_result"?{result:d.result}:{}),...trunc,...(ev.sequence!=null?{sequence:ev.sequence}:{}),done:ev.type==="tool_result"||d.done===true});return;
      }
      case "error": {
        const message = str(d.message || d.content);
        const accountAction = parseAccountAction(d.account_action);
        const ttlKey = d.code === "managed_machine_expired" && d.machine_id ? `error:ttl:${str(d.machine_id)}` : "";
        this.close();
        const prev = this.items[this.items.length - 1];
        if (!ttlKey && message.trim() && prev?.kind === "error" && similarErrorText(prev.text, message)) {
          const prevClean = !isRawTechnicalError(prev.text);
          const nextTechnical = isRawTechnicalError(message);
          // Prefer a concise human-readable error over a raw JSON/stderr wrapper of the same failure.
          const replaceText = !prev.terminal && (
            (prevClean && !nextTechnical && message.trim().length > prev.text.trim().length) ||
            (!prevClean && !nextTechnical)
          );
          if (replaceText || (accountAction && !prev.accountAction)) {
            this.put(this.items.length - 1, { ...prev, ...(replaceText ? { text: message } : {}), ...(accountAction && !prev.accountAction ? { accountAction } : {}) });
          }
          return;
        }
        this.items.push({ kind: "error", key: ttlKey || this.key("error"), text: message, ...(ttlKey ? { title: "Managed VM reached TTL" } : {}), ...(accountAction ? { accountAction } : {}) });
        return;
      }
      case "system": {
        const ttlKey = d.code === "managed_machine_expiry_cleaned" && d.machine_id ? `error:ttl:${str(d.machine_id)}` : "";
        const cleaned = ttlKey && str(d.message || d.content).trim();
        if (cleaned) {
          for (let i = this.items.length; i--; ) {
            const r = this.items[i];
            if (r.kind === "error" && r.key === ttlKey) { this.put(i, { ...r, title: "Managed VM lease closed", text: cleaned }); break; }
          }
        }
        return;
      }
      case "mission_status_changed": {
        const status = str(d.status).toLowerCase();
        // Remote completion carries finalText even when the last stream batch was lost.
        // Never promote a generic job summary or an earlier turn to assistant prose.
        if (["completed", "done", "awaiting_user", "waiting_user"].includes(status)) {
          const index = this.bubbles.get("text_delta_latest");
          const row = index == null ? undefined : this.items[index];
          const answer = str(d.content) || str(d.summary);
          if (index != null && row?.kind === "text" && row.live && row.text.trim() &&
              answer.length > row.text.length && answer.startsWith(row.text)) {
            this.put(index, { ...row, text: answer, live: false });
            this.lastFinal = index;
          }
        }
        if (isTerminalOrStoppedStatus(status)) {
          this.close();
          this.hoistTrailingThoughts();
        }
        const metaObj = d.metadata as Record<string, unknown> | undefined;
        const answerOutcome = metaObj?.answer_outcome ?? d.answer_outcome;
        const hasMetaError = typeof metaObj?.error === "string" && !!metaObj.error.trim();
        // `settleRemoteAnswer` on older Core builds wrote partial assistant prose into `content`
        // with `metadata.answer_outcome = "failed"` (never an error string); ignore that prose so
        // it never creates a second "Mission failed" card after the real error event.
        const rawSummary = answerOutcome === "failed" && !hasMetaError
          ? ""
          : str(statusSummary(d) ?? d.content).trim();
        const summary = rawSummary;
        if (isFailedStatus(status) || status === "interrupted") {
          const lastUser = this.lastUser;
          // The harness already reported the concrete failure; the status summary
          // ("Remote node 'x' finished") would only add a second, vaguer card.
          let terminalIndex = -1;
          for(let i=this.items.length-1;i>lastUser;i--)if(this.items[i].kind==="error"&&(this.items[i] as Extract<StreamItem,{kind:"error"}>).terminal){terminalIndex=i;break;}
          const terminal = this.items[terminalIndex];
          // Later lifecycle evidence can invalidate an earlier recovery promise.
          // Do not hide it merely because a partial response created an error row.
          if(terminal?.kind==="error" && status==="interrupted" && summary) {
            this.put(terminalIndex,{...terminal,title:"Mission interrupted",text:summary==="Cancelled by user"?"The execution was interrupted before completion. Resume to continue from the saved conversation.":summary});
          }
          const matchesTurnAssistantText = !!summary && this.items.slice(lastUser + 1).some(row => row.kind === "text" && similarErrorText(row.text, summary));
          const genericSummary = !summary || summary === "Model error" || summary === "Task execution failed unexpectedly" ||
            /^Remote node ['"].+['"] finished$/i.test(summary) ||
            /^Remote \w+ job [0-9a-f-]{36}\b.*finished with state ['"]failed['"]/i.test(summary) ||
            matchesTurnAssistantText;
          let priorErrorIndex = -1;
          if (terminalIndex < 0) {
            for (let i = this.items.length - 1; i > lastUser; i--) {
              const row = this.items[i];
              if (row.kind === "error" && row.text.trim() && (genericSummary || similarErrorText(row.text, summary))) { priorErrorIndex = i; break; }
            }
          }
          if (priorErrorIndex >= 0) {
            const prior = this.items[priorErrorIndex] as Extract<StreamItem, { kind: "error" }>;
            this.put(priorErrorIndex, { ...prior, terminal: true });
          } else if (summary && !matchesTurnAssistantText) {
            const alreadyShown = terminalIndex >= 0 || this.items.slice(lastUser + 1).some(item => item.kind === "error" && similarErrorText(item.text, summary));
            if (!alreadyShown) {
              this.items.push({ kind: "error", key: this.key("error"), text: summary, terminal: true });
            }
          }
        }
        return;
      }
    }
  }
}

/**
 * Punctuation that can never be an answer on its own. Deliberately narrow:
 * `---`, `***`, `|`, backticks and brackets are all meaningful Markdown and are
 * not listed, so real content is never at risk.
 */
const FILLER_ONLY = /^[.\u2026,;]+$/;

/**
 * A finalized assistant bubble holding nothing but filler punctuation, with
 * real output still to come.
 *
 * Asking OpenCode "What's the status of the Pareto audit?" produced a bare `.`
 * between two batches of tool calls, before the real answer — rendered as its
 * own paragraph, and splitting what was one stretch of work into "Worked 5
 * tools" and "Worked 1 tool". The source of the reported live-only emission was not retained in the
 * persisted events. Only finalized bubbles are candidates here; a live
 * prefix must remain free to grow into text.
 *
 * Three conditions keep this from eating anything real:
 *  - `live` bubbles are never hidden, so a `.` that is the first token of a
 *    sentence still being streamed stays and grows normally;
 *  - something must come after it, so if `.` is all the agent ever said the
 *    user sees it rather than an empty transcript;
 *  - only sentence punctuation counts, so code, rules and tables are untouched.
 *
 * Presentation only — the underlying items, and the events behind them, are
 * unchanged.
 */
export function isFillerBubble(item: StreamItem, index: number, items: StreamItem[]): boolean {
  if (item.kind !== "text" || item.live) return false;
  if (!FILLER_ONLY.test(item.text.trim())) return false;
  // An error is not an answer: it must not license hiding the only output there
  // was. Only real text that followed does.
  for (let i = index + 1; i < items.length; i++) {
    const next = items[i];
    if (next.kind === "user" || next.kind === "error") return false;
    if (next.kind === "text" && next.text.trim() && !FILLER_ONLY.test(next.text.trim())) return true;
  }
  return false;
}

/** The transcript as shown: filler bubbles dropped, everything else intact. */
export function withoutFiller(items: StreamItem[]): StreamItem[] {
  if (items.length <= 1) return items;
  let followedByRealText = false;
  let dropped: Uint8Array | null = null;
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i];
    if (item.kind === "user" || item.kind === "error") {
      followedByRealText = false;
    } else if (item.kind === "text") {
      const trimmed = item.text.trim();
      if (trimmed && FILLER_ONLY.test(trimmed)) {
        if (!item.live && followedByRealText) {
          dropped ??= new Uint8Array(items.length);
          dropped[i] = 1;
        }
      } else if (trimmed) {
        followedByRealText = true;
      }
    }
  }
  if (!dropped) return items;
  return items.filter((_, i) => dropped![i] === 0);
}

/** A completion receipt owns only the last finalized answer in its delivered turn. */
function completedGoalAnswerIndex(items: StreamItem[]): number | undefined {
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i];
    if (item.kind === "user" && !item.queued) return undefined;
    if (item.kind === "text") return item.live ? undefined : i;
  }
}

function projectGoalAnswer(item: StreamItem): StreamItem {
  if (item.kind !== "text" || item.goalMarkedText !== undefined) return item;
  const answer = confirmedGoalAnswer(item.text);
  return answer === undefined ? item : { ...item, text: answer, goalMarkedText: item.text };
}

/** A paged history can lack the structured event but still have the completed mission record. */
export function projectCompletedGoal(items: StreamItem[]): StreamItem[] {
  const i = completedGoalAnswerIndex(items);
  if (i === undefined) return items;
  const item = projectGoalAnswer(items[i]);
  if (item === items[i]) return items;
  const copy = items.slice();
  copy[i] = item;
  return copy;
}

/** Strip standalone trailing `<!-- GOAL_COMPLETE -->` protocol markers from finalized
 * assistant answers in missions that used `/goal`, even after follow-up turns move
 * the mission out of `completed` / `remote_goal_complete`. */
export function stripGoalCompletionMarkers(items: StreamItem[]): StreamItem[] {
  let copy: StreamItem[] | undefined;
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    if (item.kind !== "text" || item.live) continue;
    const projected = projectGoalAnswer(item);
    if (projected !== item) {
      if (!copy) copy = items.slice();
      copy[i] = projected;
    }
  }
  return copy ?? items;
}

/** A delivered follow-up supersedes the previous attempt's terminal notice, and
 * subsequent turn progress (or a newer duplicate notice) supersedes a transient
 * remote-node reachability warning. Keep the raw history intact, and do not
 * dismiss failures for queued input. */
export function visibleTranscript(items: StreamItem[], isNodeOnline?: (nodeId: string) => boolean): StreamItem[] {
  let lastDelivered = -1;
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i];
    if (item.kind === "user" && !item.queued && !item.attached) {
      lastDelivered = i;
      break;
    }
  }
  const supersededError = (index: number, item: StreamItem): boolean => {
    if (item.kind !== "error") return false;
    if (supersededTransient.has(item)) return true;
    const nodeId = transientNoticeNodeId(item.text);
    const transient = !!nodeId;
    if (transient && !item.terminal && isNodeOnline?.(nodeId)) return true;
    for (let j = index + 1; j < items.length; j++) {
      const next = items[j];
      if (next.kind === "user" && !next.queued && !next.attached) return transient;
      if (transient && (next.kind === "tool" || next.kind === "think" || (next.kind === "text" && !!next.text.trim()))) return true;
      if (next.kind === "error" && (!item.terminal || !!next.terminal) && similarErrorText(item.text, next.text)) return true;
    }
    return false;
  };
  return withoutFiller(items.filter((item, index) =>
    !(item.kind === "error" && item.terminal && index < lastDelivered) &&
    !supersededError(index, item) &&
    !(item.kind === "text" && item.goalMarkedText !== undefined && !item.text.trim()),
  ));
}

const MAX_SESSION_REDUCERS = 128;
const MAX_SESSION_HISTORY = 4;

export function transcriptSessionKey(id: string, connVersion?: number): string {
  return connVersion === undefined ? `m:${id}` : `c:${connVersion}:m:${id}`;
}

export function dropTranscriptSession(session: string): void {
  reducers.delete(session);
  reducers.delete(`${session}:preview`);
}

export function dropTranscriptSessionsByPrefixIfNot(keepPrefix: string): void {
  for (const key of [...reducers.keys()]) {
    if (key.startsWith("c:") && !key.startsWith(keepPrefix)) {
      reducers.delete(key);
    }
  }
}

export function clearTranscriptSessions(): void {
  reducers.clear();
}

function bindReducer(session: string | undefined, items: StreamItem[], reducer: TranscriptReducer): void {
  anonymous.set(items, reducer);
  if (!session) return;
  const history = reducers.get(session) ?? [];
  const filtered = history.filter((entry) => !sameTimeline(entry.items, items));
  filtered.push(reducer);
  if (filtered.length > MAX_SESSION_HISTORY) {
    filtered.splice(0, filtered.length - MAX_SESSION_HISTORY);
  }
  reducers.delete(session);
  reducers.set(session, filtered);
  while (reducers.size > MAX_SESSION_REDUCERS) {
    const oldest = reducers.keys().next().value;
    if (oldest === undefined) break;
    reducers.delete(oldest);
  }
}

function reducerFor(items: StreamItem[], session?: string): TranscriptReducer | undefined {
  const exact = anonymous.get(items);
  if (exact) {
    if (session) {
      const history = reducers.get(session);
      if (history) {
        reducers.delete(session);
        reducers.set(session, history);
      }
    }
    return sameTimeline(exact.items, items) ? exact.clone() : exact.reindexFromItems(items);
  }
  if (session) {
    const history = reducers.get(session);
    if (history && history.length > 0) {
      reducers.delete(session);
      reducers.set(session, history);
      for (let i = history.length - 1; i >= 0; i--) {
        if (sameTimeline(history[i].items, items)) {
          return history[i].clone();
        }
      }
      if (items.length > 0) {
        return history[history.length - 1].reindexFromItems(items);
      }
    }
  }
  return undefined;
}

function buildTranscriptForSession(events: StreamEvent[], session?: string): StreamItem[] {
  const reducer = new TranscriptReducer();
  for (const event of events) reducer.apply(event);
  bindReducer(session, reducer.items, reducer);
  return reducer.items;
}

export function buildTranscript(events: StreamEvent[]): StreamItem[];
export function buildTranscript(events: StreamEvent[], session?: string): StreamItem[];
export function buildTranscript(events: StreamEvent[]): StreamItem[] {
  return buildTranscriptForSession(events, arguments[1] as string | undefined);
}

/** Restore reducer indices (`users`, `tools`, `bubbles`, `seen`, `lastUser`, `lastFinal`)
 * for pre-digested `settledItems` loaded from IndexedDB so subsequent `applyStreamEvents`
 * deltas apply cleanly without full replay. */
export function rehydrateTranscript(items: StreamItem[], session?: string): StreamItem[] {
  const reducer = new TranscriptReducer().reindexFromItems(items);
  bindReducer(session, reducer.items, reducer);
  return reducer.items;
}

type UserItem = Extract<StreamItem, { kind: "user" }>;
/** Remove user rows (a cancelled, retracted or elsewhere-delivered message)
 * through the reducer. A plain `filter` produced an array without reducer
 * state, and the next live event threw ("must originate from
 * buildTranscript"): every later text of the turn was dropped until a full
 * resync — after a Send now, the new turn's reply. */
export function removeUsers(items: StreamItem[], match: (item: UserItem) => boolean, session?: string): StreamItem[] {
  if (!items.some(item => item.kind === "user" && match(item))) return items;
  const reducer = reducerFor(items, session);
  if (!reducer) return items.filter(item => item.kind !== "user" || !match(item));
  reducer.items = items.slice();
  for (let i = reducer.items.length - 1; i >= 0; i--) {
    const item = reducer.items[i];
    if (item.kind === "user" && match(item)) reducer.removeAt(i);
  }
  bindReducer(session, reducer.items, reducer);
  return reducer.items;
}

/** Rewrite user rows in place (same positions), keeping reducer state. */
export function mapUsers(items: StreamItem[], update: (item: UserItem) => UserItem, session?: string): StreamItem[] {
  let changed = false;
  const next = items.map(item => { if (item.kind !== "user") return item; const updated = update(item); if (updated !== item) changed = true; return updated; });
  if (!changed) return items;
  const reducer = reducerFor(items, session);
  if (reducer) { reducer.items = next; bindReducer(session, next, reducer); }
  return next;
}

export function applyStreamEvent(items: StreamItem[], event: StreamEvent, session?: string): StreamItem[] {
  return applyStreamEvents(items, [event], session);
}

/** One copy per transport batch; reducer ordering and deduplication are unchanged. */
export function applyStreamEvents(items: StreamItem[], events: StreamEvent[], session?: string): StreamItem[] {
  if (!events.length) return items;
  let reducer = reducerFor(items, session);
  if (!reducer) {
    if (items.length) throw new Error("Transcript must originate from buildTranscript");
    reducer = new TranscriptReducer();
  }
  const working = items.slice();
  reducer.items = working;
  for (const event of events) reducer.apply(event);
  // An event that changed nothing (activity, status, a duplicate) keeps the
  // array identity: a new one would re-run every memo and the turn list.
  if (reducer.items.length === items.length && reducer.items.every((item, index) => item === items[index])) {
    reducer.items = items;
    bindReducer(session, items, reducer);
    return items;
  }
  bindReducer(session, reducer.items, reducer);
  return reducer.items;
}

/** Keep the previous object for every row a re-read left unchanged (same key,
 * same fields), and the previous array when nothing changed at all. Positions
 * follow `next` and its reducer state is kept, so later live events apply as
 * usual. A running conversation is re-read every 10s; without this each read
 * replaced every row and re-diffed the whole transcript. */
export function reuseUnchanged(prev: StreamItem[], next: StreamItem[], session?: string): StreamItem[] {
  if (prev === next || !prev.length) return next;
  const old = new Map(prev.map(item => [item.key, item]));
  let reused = 0;
  let out = next.map(item => {
    const was = old.get(item.key);
    if (was && was !== item && was.kind === item.kind && supersededTransient.has(was) === supersededTransient.has(item) && shallowEqual(was, item)) { reused++; return was; }
    return item;
  });
  if (!reused) return next;
  if (out.length === prev.length && out.every((item, index) => item === prev[index])) out = prev;
  const reducer = reducerFor(next, session);
  if (reducer) { reducer.items = out; bindReducer(session, out, reducer); }
  return out;
}

/** True when the transcript still holds an unfinished tool call, open thinking
 * block, or live streaming text bubble. */
export function hasOpenTranscriptItems(items: readonly StreamItem[]): boolean {
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    if ((item.kind === "tool" || item.kind === "think") && !item.done) return true;
    if (item.kind === "text" && item.live) return true;
  }
  return false;
}

/** True when the latest delivered user turn has a settled non-empty assistant
 * reply covering any trailing tool calls or thinking rows. A mid-turn preamble
 * (`text_delta` closed without an `assistant_message` receipt, or an earlier
 * bubble whose sequence precedes later tools) is not a final reply. */
export function hasSettledTurnReply(
  items: readonly StreamItem[],
  options?: { allowNonCompletedError?: boolean },
): boolean {
  let lastUser = -1;
  for (let i = items.length - 1; i >= 0; i--) {
    const item = items[i];
    if (item.kind === "user" && !item.queued) {
      lastUser = i;
      break;
    }
  }
  if (lastUser < 0) return false;
  const allowError = options?.allowNonCompletedError === true;
  let sawTrailingActivity = false;
  let maxToolSeq = 0;
  let hasUnsequencedTrailingTool = false;
  for (let i = items.length - 1; i > lastUser; i--) {
    const item = items[i];
    if (item.kind === "user" && item.queued) continue;
    if (item.kind === "text") {
      if (item.live) return false;
      if (!item.text.trim()) continue;
      if (!sawTrailingActivity) return true;
      // `text_delta_latest` opens at the first streamed delta and is finalized in
      // place by the turn's `assistant_message` (`item.sequence > maxToolSeq`),
      // whereas an unreceipted preamble closed while unfocused has `sequence === undefined`.
      if (
        !hasUnsequencedTrailingTool &&
        ((typeof item.sequence === "number" && maxToolSeq > 0 && item.sequence > maxToolSeq) ||
          (maxToolSeq === 0 && Boolean(item.eventId)))
      ) {
        return true;
      }
      continue;
    }
    if (!sawTrailingActivity && allowError && item.kind === "error") return true;
    if (item.kind === "tool") {
      sawTrailingActivity = true;
      if (typeof item.sequence === "number" && item.sequence > 0) {
        if (item.sequence > maxToolSeq) maxToolSeq = item.sequence;
      } else {
        hasUnsequencedTrailingTool = true;
      }
    } else if (item.kind === "think" || item.kind === "error") {
      sawTrailingActivity = true;
    }
  }
  return false;
}

/** Close any lingering open tool/thinking/live-text rows when the mission's
 * authoritative status is already stopped/archived. Keeps array identity when
 * nothing is open so memos and keyed rows do not re-render. */
export function settleTranscriptForStoppedMission(items: StreamItem[]): StreamItem[] {
  if (!hasOpenTranscriptItems(items)) return items;
  return items.map(item => {
    if (item.kind === "tool" && !item.done) return { ...item, done: true, unresolved: true };
    if (item.kind === "think" && !item.done) return { ...item, done: true };
    if (item.kind === "text" && item.live) return { ...item, live: false };
    return item;
  });
}

/** A waiting agent may have sent just the introduction to a questionnaire. */
export function missingQuestionList(items: readonly StreamItem[], status?: string): boolean {
  if (status !== "awaiting_user" && status !== "waiting_user") return false;
  for (let i = items.length - 1; i >= 0; i--) {
    const row = items[i];
    if ((row.kind === "user" && !row.queued) || row.kind === "error") return false;
    if (row.kind === "text") {
      return !row.live && /(?:^|\n)\s*(?:please\s+)?(?:answer|here are|i have)\b[^\n]{0,80}\bquestions\b[^\n]{0,200}:\s*$/i.test(row.text.slice(-320));
    }
  }
  return false;
}
