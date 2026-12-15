import { markScrollIntent } from "./mission/scrollPolicy";

const SCROLLER_SELECTOR = ".btw-thread, .scroll, .file-preview, .page, .s-body";
const INTERACTIVE_EXCLUSION =
  "button, a, input, textarea, select, summary, [contenteditable='true'], [contenteditable=''], " +
  ".transcript-scroll-thumb, .composer-scroll-thumb, .file-panel-resize, .composer, .btw-composer-dock, .dock, .mermaid-stage";
const NON_SELECTABLE_TARGET =
  ".btw-composer-dock, .dock, button, .codeblock-head, .mermaid-head, .mermaid-svg, .transcript-scroll-thumb";

export const SELECTION_EDGE_ZONE_PX = 36;
export const SELECTION_DRAG_THRESHOLD_PX = 3;
export const SELECTION_MAX_STEP_PX = 18;

export interface VisibleSelectionBounds {
  left: number;
  right: number;
  top: number;
  bottom: number;
}

/**
 * Compute the unobscured vertical & horizontal viewport of a scrollable prose container,
 * clipping off any floating bottom composer overlay (`.dock` or `.btw-composer-dock`) so
 * drag-selecting downward into the composer band autoscrolls the container instead of
 * hit-testing the post-scroller dock sibling and snapping DOM Selection to EOF.
 */
export function computeVisibleSelectionBounds(
  scrollerRect: { left: number; right: number; top: number; bottom: number },
  dockTop: number | null,
): VisibleSelectionBounds {
  const top = scrollerRect.top;
  const bottom =
    dockTop !== null && dockTop > top + 48
      ? Math.min(scrollerRect.bottom, dockTop)
      : scrollerRect.bottom;
  return { left: scrollerRect.left, right: scrollerRect.right, top, bottom };
}

/**
 * Compute per-frame (`requestAnimationFrame`) vertical scroll delta in CSS pixels when
 * an active primary selection drag enters the top or bottom `zonePx` band (or crosses
 * past `bounds.top` / `bounds.bottom` into a header or floating composer dock).
 */
export function computeAutoscrollDelta(
  pointerY: number,
  bounds: Pick<VisibleSelectionBounds, "top" | "bottom">,
  zonePx = SELECTION_EDGE_ZONE_PX,
  maxStepPx = SELECTION_MAX_STEP_PX,
): number {
  if (bounds.bottom <= bounds.top + 16 || zonePx <= 0) return 0;
  const topEdge = bounds.top + zonePx;
  const bottomEdge = bounds.bottom - zonePx;
  if (pointerY < topEdge) {
    const depth = Math.min(zonePx * 3, topEdge - pointerY);
    return -Math.max(2, Math.min(maxStepPx, Math.round((depth / zonePx) * 10)));
  }
  if (pointerY > bottomEdge) {
    const depth = Math.min(zonePx * 3, pointerY - bottomEdge);
    return Math.max(2, Math.min(maxStepPx, Math.round((depth / zonePx) * 10)));
  }
  return 0;
}

/** Clamp a pointer coordinate inside the active scroller's unobscured prose viewport. */
export function clampSelectionPoint(
  x: number,
  y: number,
  bounds: VisibleSelectionBounds,
): { x: number; y: number } {
  const minX = Math.min(bounds.right, bounds.left + 8);
  const maxX = Math.max(minX, bounds.right - 8);
  const minY = Math.min(bounds.bottom, bounds.top + 4);
  const maxY = Math.max(minY, bounds.bottom - 6);
  return {
    x: Math.max(minX, Math.min(maxX, x)),
    y: Math.max(minY, Math.min(maxY, y)),
  };
}

function measureScrollerBounds(scroller: HTMLElement): VisibleSelectionBounds {
  const r = scroller.getBoundingClientRect();
  const sib = scroller.nextElementSibling;
  const dockTop =
    sib instanceof HTMLElement && sib.matches(".dock, .btw-composer-dock")
      ? sib.getBoundingClientRect().top
      : null;
  return computeVisibleSelectionBounds(r, dockTop);
}

function caretAtPoint(doc: Document, x: number, y: number): { node: Node; offset: number } | null {
  if (typeof doc.caretRangeFromPoint === "function") {
    const r = doc.caretRangeFromPoint(x, y);
    if (r) return { node: r.startContainer, offset: r.startOffset };
  }
  const anyDoc = doc as Document & {
    caretPositionFromPoint?: (px: number, py: number) => { offsetNode: Node; offset: number } | null;
  };
  if (typeof anyDoc.caretPositionFromPoint === "function") {
    const p = anyDoc.caretPositionFromPoint(x, y);
    if (p) return { node: p.offsetNode, offset: p.offset };
  }
  return null;
}

function extendSelectionInScroller(scroller: HTMLElement, x: number, y: number): void {
  const doc = scroller.ownerDocument;
  const win = doc.defaultView;
  const sel = win?.getSelection();
  if (!sel || sel.rangeCount === 0) return;
  const b = measureScrollerBounds(scroller);
  const pt = clampSelectionPoint(x, y, b);
  const caret = caretAtPoint(doc, pt.x, pt.y);
  if (!caret || !scroller.contains(caret.node)) return;
  const hostEl = caret.node instanceof Element ? caret.node : caret.node.parentElement;
  if (hostEl?.closest(NON_SELECTABLE_TARGET)) return;
  try {
    sel.extend(caret.node, caret.offset);
  } catch {
    /* ignore cross-shadow or detached selection endpoints */
  }
}

let selectionAutoscrollInstalled = false;

export function installSelectionAutoscroll(): () => void {
  if (selectionAutoscrollInstalled || typeof window === "undefined" || typeof document === "undefined") {
    return () => {};
  }
  selectionAutoscrollInstalled = true;

  let activeScroller: HTMLElement | null = null;
  let activeTextarea: HTMLTextAreaElement | null = null;
  let dragging = false;
  let downX = 0;
  let downY = 0;
  let ptrX = 0;
  let ptrY = 0;
  let rafId = 0;

  const stop = () => {
    activeScroller = null;
    activeTextarea = null;
    dragging = false;
    if (rafId && typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(rafId);
    }
    rafId = 0;
  };

  const step = () => {
    rafId = 0;
    if (activeTextarea) {
      if (!dragging || !activeTextarea.isConnected) {
        stop();
        return;
      }
      const r = activeTextarea.getBoundingClientRect();
      const dy = computeAutoscrollDelta(ptrY, r, 18, 14);
      if (dy === 0) return;
      const maxTop = Math.max(0, activeTextarea.scrollHeight - activeTextarea.clientHeight);
      const prev = activeTextarea.scrollTop;
      const next = Math.max(0, Math.min(maxTop, prev + dy));
      if (Math.abs(next - prev) >= 0.5) activeTextarea.scrollTop = next;
      if ((dy < 0 && next > 0.5) || (dy > 0 && next < maxTop - 0.5)) {
        rafId = requestAnimationFrame(step);
      }
      return;
    }
    if (!activeScroller || !dragging || !activeScroller.isConnected) {
      stop();
      return;
    }
    const b = measureScrollerBounds(activeScroller);
    const dy = computeAutoscrollDelta(ptrY, b);
    if (dy === 0) return;
    const maxTop = Math.max(0, activeScroller.scrollHeight - activeScroller.clientHeight);
    const prev = activeScroller.scrollTop;
    const next = Math.max(0, Math.min(maxTop, prev + dy));
    if (Math.abs(next - prev) >= 0.5) {
      markScrollIntent(activeScroller);
      activeScroller.scrollTop = next;
      extendSelectionInScroller(activeScroller, ptrX, ptrY);
    }
    if ((dy < 0 && next > 0.5) || (dy > 0 && next < maxTop - 0.5)) {
      rafId = requestAnimationFrame(step);
    }
  };

  const onMouseDown = (e: MouseEvent) => {
    if (e.button !== 0 || e.defaultPrevented) return;
    const el = e.target instanceof Element ? e.target : e.target instanceof Node ? e.target.parentElement : null;
    if (el instanceof HTMLTextAreaElement && el.scrollHeight > el.clientHeight + 1) {
      if (el.clientWidth > 0 && e.clientX >= el.getBoundingClientRect().left + el.clientWidth - 10) return;
      activeScroller = null;
      activeTextarea = el;
      dragging = false;
      downX = ptrX = e.clientX;
      downY = ptrY = e.clientY;
      return;
    }
    if (!el || el.closest(INTERACTIVE_EXCLUSION)) return;
    const scroller = el.closest<HTMLElement>(SCROLLER_SELECTOR);
    if (!scroller || scroller.scrollHeight <= scroller.clientHeight + 1) return;
    // Ignore clicks on native scrollbar gutters.
    if (scroller.clientWidth > 0 && e.clientX >= scroller.getBoundingClientRect().left + scroller.clientWidth) return;
    activeTextarea = null;
    activeScroller = scroller;
    dragging = false;
    downX = ptrX = e.clientX;
    downY = ptrY = e.clientY;
  };

  const onMouseMove = (e: MouseEvent) => {
    if (!activeScroller && !activeTextarea) return;
    if ((e.buttons & 1) === 0) {
      stop();
      return;
    }
    ptrX = e.clientX;
    ptrY = e.clientY;
    if (!dragging) {
      if (Math.hypot(ptrX - downX, ptrY - downY) < SELECTION_DRAG_THRESHOLD_PX) return;
      dragging = true;
    }
    if (activeTextarea) {
      const r = activeTextarea.getBoundingClientRect();
      if (computeAutoscrollDelta(ptrY, r, 18, 14) !== 0 && !rafId && typeof requestAnimationFrame === "function") {
        rafId = requestAnimationFrame(step);
      }
      return;
    }
    if (!activeScroller) return;
    const b = measureScrollerBounds(activeScroller);
    // Prevent WebKit from hit-testing sibling overlays outside `[b.top, b.bottom]` (such as
    // `.btw-composer-dock` or `.dock` after the scroller in DOM order, which would jump DOM
    // Selection across off-screen turns to EOF) and extend selection to the clamped edge line.
    if (ptrY >= b.bottom - 2 || ptrY <= b.top + 2) {
      e.preventDefault();
      extendSelectionInScroller(activeScroller, ptrX, ptrY);
    }
    if (computeAutoscrollDelta(ptrY, b) !== 0 && !rafId && typeof requestAnimationFrame === "function") {
      rafId = requestAnimationFrame(step);
    }
  };

  const onMouseUp = () => stop();

  window.addEventListener("mousedown", onMouseDown, true);
  window.addEventListener("mousemove", onMouseMove, { capture: true, passive: false });
  window.addEventListener("mouseup", onMouseUp, true);
  window.addEventListener("blur", onMouseUp);

  return () => {
    stop();
    selectionAutoscrollInstalled = false;
    window.removeEventListener("mousedown", onMouseDown, true);
    window.removeEventListener("mousemove", onMouseMove, true);
    window.removeEventListener("mouseup", onMouseUp, true);
    window.removeEventListener("blur", onMouseUp);
  };
}
