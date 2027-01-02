import { isSyntheticRemoteAssistantNote, sideAnswer, type SideAnswer } from "./btwAgent";
import { storedToStream, type StoredEvent, type StreamEvent } from "./stream";
import { TranscriptReducer } from "./transcriptModel";

/** The text of a running side answer (docs/specs/side-questions.md). The sync socket sends only its
 * new pieces, so the text is the stored turn plus the pieces after it. */
export class BtwLiveText {
  private words = new TranscriptReducer();
  private pieces: StreamEvent[] = [];
  /** Nothing before the next piece is missing. Until then pieces are kept, not shown. */
  private whole = false;
  private gaps = 0;
  /** The subscription has caught up. Pieces stored before that are not sent, and one may arrive first. */
  private connected = false;
  /** The turn's user message, and the newest stored event read. */
  private from = 0;
  private through = 0;

  answer(): SideAnswer {
    return sideAnswer(this.words.items.flatMap(item => (item.kind === "text" ? [item.text] : [])));
  }

  /** A piece may have been lost. Only a read that starts after this can fill it in, and only while
   * connected: pass true once the subscription caught up, false when it was lost. */
  gap(connected = this.connected) {
    this.connected = connected;
    this.whole = false;
    this.gaps++;
  }

  /** Call before reading the stored turn and pass the result to `stored`. */
  mark() {
    return this.gaps;
  }

  /** A user message on the stream starts a turn whose pieces are complete from the first one.
   * False when a stored read already covers it: that turn's text is here. */
  turn(sequence?: number): boolean {
    if (sequence !== undefined && sequence <= this.through) return false;
    this.words = new TranscriptReducer();
    this.from = sequence ?? this.through;
    this.pieces = this.pieces.filter(event => (event.sequence ?? 0) > this.from);
    this.whole = this.connected;
    // A read under way may not contain this turn yet: read again at once.
    this.gaps++;
    return true;
  }

  /** The answer to show now, if it is known from its start. */
  push(event: StreamEvent): SideAnswer | undefined {
    // A reconnected stream can send a piece twice. A queued question does not end the running answer.
    if (event.sequence !== undefined && (event.sequence <= this.through || this.pieces.some(piece => piece.sequence === event.sequence))) return;
    if (event.type === "user_message") return;
    this.pieces.push(event);
    if (!this.whole) {
      if (event.type !== "text_delta" || event.data.mode === "delta") return;
      // A full text replaces every earlier piece of itself. It needs only the steps before it,
      // and `words` ignores a step it already has.
      for (const piece of this.pieces) if (piece !== event && piece.type !== "text_delta") this.words.apply(piece);
      this.whole = true;
    }
    this.words.apply(event);
    return this.answer();
  }

  /** Everything known so far is in `answer()`. Otherwise it is only the stored part. */
  complete() {
    return this.whole;
  }

  /** Rebuild from the turn's stored events. False when a gap opened during the read: read again at once. */
  stored(turn: StoredEvent[], through: number, mark: number): boolean {
    this.through = Math.max(this.through, through);
    const current = mark === this.gaps;
    this.whole = current && this.connected;
    this.pieces = this.pieces.filter(event => (event.sequence ?? Infinity) > through).sort((a, b) => (a.sequence ?? Infinity) - (b.sequence ?? Infinity) || 0);
    this.words = new TranscriptReducer();
    for (const row of turn) {
      // Automatic messages inside a turn do not end its answer.
      if (row.sequence <= this.from || row.event_type === "user_message") continue;
      if (row.event_type === "assistant_message" && isSyntheticRemoteAssistantNote(row.content)) continue;
      const event = storedToStream(row);
      if (event) this.words.apply(event);
    }
    if (this.whole) for (const event of this.pieces) this.words.apply(event);
    return current;
  }
}
