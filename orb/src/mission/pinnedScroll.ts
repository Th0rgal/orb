import { createSignal, getOwner, onCleanup } from "solid-js";
import { NEAR, correct, scrollEvent, setScrollKeeper } from "./scrollPolicy";

/** Scroll anchoring shared by every conversation view (missions, cloud agents, /btw side questions).
 *
 * - Pinned (following the bottom) changes only on the reader's own scrolling
 *   (wheel, touch, navigation keys or scrollbar drag) or an explicit upward
 *   programmatic jump (chapter, search reveal). Moving up unpins at once; coming
 *   back within `NEAR` px of the bottom pins again. Layout changes (streamed
 *   lines, column/viewport resizes, narration folding, clamping) never flip it.
 * - Pinned: every resize of the viewport, column, blocks or dock keeps the bottom in view.
 * - Not pinned: the element at the top of the viewport is the anchor; after a
 *   resize it is put back at the same screen position, so content growing or
 *   folding anywhere leaves what the reader is looking at still. (CSS
 *   `overflow-anchor` stays off: the virtual list corrects its own rows, and
 *   the browser's choice of anchor fights both.)
 * - Not pinned, the column never shrinks: when content below the reader
 *   folds away (narration joining the Worked fold), its height is held as a
 *   reserve so the browser does not clamp the scroll up into what they read.
 *   The reserve goes as soon as they follow the bottom again.
 * - This is the only owner of the position: other code that changes the
 *   layout (virtual rows, panel resizes) calls the keeper instead of moving
 *   scrollTop, so a change is never corrected twice. The decisions are
 *   `scrollPolicy.ts`, proven in lean/Orb/Scroll.lean. */
/** Input within this window of a scroll event makes it the reader's. */
const INTENT_MS = 300;
const NAV_KEYS = new Set(["ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End", " "]);
const TURN_SELECTOR = "[data-turn-key], [data-side-turn]";

/** scrollTo where available (jsdom has none). */
const toBottom = (el: HTMLElement) => { if (typeof el.scrollTo === "function") el.scrollTo({ top: el.scrollHeight }); else el.scrollTop = el.scrollHeight; };
const gapOf = (el: HTMLElement) => el.scrollHeight - el.scrollTop - el.clientHeight;
const editable = (t: EventTarget | null) => t instanceof HTMLElement && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName));
const isHiddenEl = (el: Element | null | undefined) => Boolean(el?.closest("[hidden]"));

export function createPinnedScroll(o: { key: () => string; onResize?: () => void; onUpwardAtTop?: () => void }) {
  let scroller: HTMLDivElement | undefined;
  let detach: (() => void) | undefined;
  const [pinned, setPinned] = createSignal(true);
  let landedFor = "";
  let intentAt = -Infinity, dragging = false, selectingText = false, lastTop = 0, lastScrollHeight = 0, lastClientHeight = 0, lastClientWidth = 0, lastColHeight = 0, jumping = false;
  let anchor: { el: Element; top: number; row: Element | null; rowTop: number } | undefined;
  let content: HTMLElement | undefined, held = 0;
  let anchorRaf = 0, refineRaf = 0, anchorDirty = false, scrolledThisFrame = false;
  const cancelAnchorTimers = () => {
    if (anchorRaf) { cancelAnimationFrame(anchorRaf); anchorRaf = 0; }
    if (refineRaf) { cancelAnimationFrame(refineRaf); refineRaf = 0; }
  };
  const reserve = (px: number) => { held = px; scroller?.style.setProperty("--scroll-reserve", px ? `${px}px` : ""); };
  const intent = () => dragging || performance.now() - intentAt < INTENT_MS;
  const recordGeometry = (el: HTMLElement | undefined, top?: number, sh?: number, ch?: number, cw?: number, colH?: number) => {
    lastTop = top ?? (el?.scrollTop ?? 0);
    lastScrollHeight = sh ?? (el?.scrollHeight ?? 0);
    lastClientHeight = ch ?? (el?.clientHeight ?? 0);
    lastClientWidth = cw ?? (el?.clientWidth ?? 0);
    lastColHeight = colH ?? (content?.offsetHeight ?? 0);
  };
  const syncBottom = (el: HTMLElement) => {
    // The dock, transcript and ResizeObserver can settle the same frame.
    // Avoid another programmatic scroll when already at the bottom.
    if (gapOf(el) >= 0.5) toBottom(el);
    recordGeometry(el);
  };
  /** Fast O(log N) lookup of the first visible turn row without forcing a full-page hit-test. */
  const findTopTurnFast = (el: HTMLElement, boxTop: number): Element | null => {
    const vroot = el.querySelector<HTMLElement>("[data-virtual-transcript]") ?? (el.matches(".btw-thread") ? el : null);
    const children = vroot?.children;
    if (children && children.length > 0) {
      let lo = 0, hi = children.length - 1, hit = -1;
      while (lo <= hi) {
        const mid = (lo + hi) >>> 1;
        const r = children[mid]!.getBoundingClientRect();
        if (r.bottom > boxTop) { hit = mid; hi = mid - 1; } else { lo = mid + 1; }
      }
      if (hit >= 0) {
        for (let i = hit; i < children.length; i++) {
          const c = children[i]!;
          if (c.hasAttribute("data-turn-key") || c.hasAttribute("data-side-turn")) return c;
        }
      }
    }
    return null;
  };
  const remember = (fast = false) => {
    anchorDirty = false;
    if (jumping || isHiddenEl(scroller)) return;
    const el = scroller;
    recordGeometry(el);
    // Hit-testing forces layout: only a reader who is not following needs an anchor.
    if (!el || pinned()) { anchor = undefined; return; }
    const box = el.getBoundingClientRect();
    if (fast) {
      const row = findTopTurnFast(el, box.top);
      if (row) {
        const rowTop = row.getBoundingClientRect().top;
        anchor = { el: row, top: rowTop, row, rowTop };
        return;
      }
    }
    if (typeof document.elementFromPoint !== "function") { anchor = undefined; return; }
    const hit = document.elementFromPoint(box.left + box.width / 2, box.top + 8);
    let row = hit?.closest(TURN_SELECTOR) ?? null;
    let target: Element | null | undefined = hit;
    // A container (the column, the list, a gap spacer) does not move with what
    // is inserted inside it, e.g. older turns paged in above: anchor on the
    // first turn the reader sees instead.
    if (!row) {
      row = findTopTurnFast(el, box.top) ?? [...el.querySelectorAll(TURN_SELECTOR)].find(r => r.getBoundingClientRect().bottom > box.top) ?? null;
      target = row;
    }
    anchor = target && target !== el && el.contains(target) ? { el: target, top: target.getBoundingClientRect().top, row, rowTop: row?.getBoundingClientRect().top ?? 0 } : undefined;
  };
  /** Coalesce anchor capture to once per frame during active scrolling (using fast turn lookup),
   * then refine to exact sub-element anchor on the first idle frame after scrolling stops
   * (zero `elementFromPoint` calls during continuous scroll, exact sub-element anchor within 1 frame). */
  const scheduleRemember = () => {
    anchorDirty = true;
    scrolledThisFrame = true;
    if (refineRaf) { cancelAnimationFrame(refineRaf); refineRaf = 0; }
    if (!anchorRaf) {
      anchorRaf = requestAnimationFrame(() => {
        anchorRaf = 0;
        scrolledThisFrame = false;
        if (anchorDirty && !jumping && !isHiddenEl(scroller)) remember(true);
        if (!jumping && !pinned() && scroller?.isConnected && !isHiddenEl(scroller)) {
          refineRaf = requestAnimationFrame(() => {
            refineRaf = 0;
            if (!scrolledThisFrame && !jumping && !pinned() && scroller?.isConnected && !isHiddenEl(scroller)) {
              remember(false);
            }
          });
        }
      });
    }
  };
  /** Put the anchor back where the reader saw it. A folded-away anchor falls back to its turn. */
  const restore = (fromKeeper = false) => {
    if (jumping || selectingText || isHiddenEl(scroller)) return;
    const el = scroller;
    if (!el) return;
    // When `onScroll` has already accepted a reader scroll and scheduled a
    // deferred anchor capture (`anchorDirty`), `anchor` still belongs to the
    // pre-scroll viewport and `lastTop` already matches `el.scrollTop`.
    // Restoring that stale anchor would snap the reader back to before their
    // scroll; refresh the anchor from the current viewport instead.
    if (!pinned() && anchorDirty) {
      remember(true);
      return;
    }
    // A dock settle can run between a wheel move and the DOM scroll event.
    // If the anchor's document position is unchanged, restoring its old
    // screen position would undo that move. A prepend or virtual row shift
    // changes document position and still needs the normal correction below.
    const delta = el.scrollTop - lastTop;
    if (!pinned() && intent() && Math.abs(delta) >= 0.5 && el.clientHeight === lastClientHeight && el.clientWidth === lastClientWidth) {
      const growth = el.scrollHeight - lastScrollHeight;
      const unclamped = growth >= 0 || delta > 0;
      const readerMoved = !fromKeeper && (!growth || (!content && growth > 0) || delta > 0.5);
      if (readerMoved || (unclamped && anchor?.el.isConnected && Math.abs(anchor.el.getBoundingClientRect().top + delta - anchor.top) < 0.5)) {
        remember(true);
        return;
      }
    }
    const height = content?.offsetHeight ?? 0;
    const hasConnectedAnchor = Boolean(anchor && (anchor.el.isConnected || anchor.row?.isConnected));
    if (!hasConnectedAnchor) {
      if (held) reserve(0);
      if (gapOf(el) < NEAR && !intent()) {
        setPinned(true);
        syncBottom(el);
        return;
      }
      remember();
      return;
    }
    const [target, top] = anchor!.el.isConnected ? [anchor!.el, anchor!.top] : anchor!.row?.isConnected ? [anchor!.row, anchor!.rowTop] : [null, 0];
    if (target) {
      if (content && height < lastColHeight) {
        const desiredTop = Math.max(0, el.scrollTop + target.getBoundingClientRect().top - top);
        const minNeeded = Math.ceil(desiredTop + el.clientHeight);
        if (minNeeded > height && minNeeded > held) reserve(Math.min(lastColHeight, minNeeded));
      }
      // Idempotent: measured from where the anchor is now, so a second settle is a no-op.
      const next = correct(el.scrollHeight, el.clientHeight, el.scrollTop, el.scrollTop + target.getBoundingClientRect().top, top);
      if (Math.abs(next - el.scrollTop) >= 0.5) el.scrollTop = next;
      if (target === anchor!.el && Math.abs(target.getBoundingClientRect().top - top) < 1) {
        recordGeometry(el);
        return;
      }
    }
    remember();
  };
  /** Record a layout-driven scrollTop shift applied by VirtualTurns without yanking
   * back to a stale pre-wheel anchor during active upward scrolling. When the reader
   * is parked (no active scroll intent), still settle the exact anchor. */
  const noteShift = (_delta: number) => {
    const el = scroller;
    if (!el || jumping || selectingText || isHiddenEl(el)) return;
    if (pinned()) {
      if (held) reserve(0);
      if (!el.querySelector(".user.editing")) syncBottom(el);
    } else if (intent()) {
      recordGeometry(el);
    } else {
      restore(true);
    }
  };
  /** Bring the position back in line with the contract after any layout change. */
  const settle = () => {
    if (!scroller || selectingText || isHiddenEl(scroller)) return;
    if (pinned()) { if (held) reserve(0); if (!scroller.querySelector(".user.editing")) syncBottom(scroller); }
    else restore(true);
  };
  const scrollIfPinned = () => {
    if (!scroller || isHiddenEl(scroller) || selectingText) return;
    if (pinned() && held) reserve(0);
    if (pinned() && !scroller.querySelector(".user.editing")) { syncBottom(scroller); }
  };
  const markIntent = () => { intentAt = performance.now(); };
  const onWheel = (e: WheelEvent) => {
    markIntent();
    if (e.deltaY < 0) {
      setPinned(false);
      if (scroller && scroller.scrollTop <= 1) o.onUpwardAtTop?.();
    } else if (e.deltaY > 0 && scroller && gapOf(scroller) < NEAR) setPinned(true);
  };
  const onKey = (e: KeyboardEvent) => {
    if (scroller?.isConnected && !isHiddenEl(scroller) && NAV_KEYS.has(e.key) && !editable(e.target)) {
      markIntent();
      if ((e.key === "ArrowUp" || e.key === "PageUp" || e.key === "Home") && scroller.scrollTop <= 1) {
        o.onUpwardAtTop?.();
      }
    }
  };
  // A press on the native scrollbar gutter or the custom overlay thumb is a scrollbar drag;
  // a primary press inside the conversation body pauses bottom-follow so streaming text never
  // yanks the document out from under the cursor mid-selection.
  const onPointerDown = (e: PointerEvent) => {
    if (!scroller?.isConnected || isHiddenEl(scroller)) return;
    const isThumb = e.target instanceof Element && e.target.classList.contains("transcript-scroll-thumb");
    const isNativeScrollbar =
      e.target === scroller &&
      scroller.clientWidth > 0 &&
      e.clientX >= scroller.getBoundingClientRect().left + scroller.clientWidth;
    if (isThumb || isNativeScrollbar) {
      dragging = true; markIntent();
      return;
    }
    if (
      e.button === 0 &&
      e.target instanceof Node &&
      scroller.contains(e.target) &&
      !(e.target instanceof Element && e.target.closest("button, a, input, textarea, select, summary"))
    ) {
      selectingText = true;
    }
  };
  const onPointerUp = () => {
    if (selectingText) {
      selectingText = false;
      const sel = typeof window !== "undefined" ? window.getSelection() : null;
      if (!sel || sel.isCollapsed) scrollIfPinned();
    }
    if (!dragging) return;
    dragging = false;
    markIntent();
    if (scroller?.isConnected && !isHiddenEl(scroller)) {
      if (gapOf(scroller) < NEAR) {
        setPinned(true);
        if (held) reserve(0);
        if (!scroller.querySelector(".user.editing")) syncBottom(scroller);
      } else if (pinned()) {
        setPinned(false);
        remember();
      }
    }
  };
  const bind = (el: HTMLDivElement | undefined) => {
    if (el === scroller) return;
    detach?.();
    detach = undefined;
    scroller = el;
    content = undefined;
    if (!el) return;
    setScrollKeeper(el, { settle, pinned, markIntent, noteShift });
    el.addEventListener("wheel", onWheel, { passive: true });
    el.addEventListener("touchstart", markIntent, { passive: true });
    el.addEventListener("touchmove", markIntent, { passive: true });
    el.addEventListener("touchend", markIntent, { passive: true });
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("pointerup", onPointerUp, true);
    window.addEventListener("pointercancel", onPointerUp, true);
    window.addEventListener("keydown", onKey);
    const observer = new ResizeObserver(() => {
      if (!el.isConnected || isHiddenEl(el)) return;
      if (pinned()) scrollIfPinned();
      else restore();
      o.onResize?.();
    });
    const blocks = new MutationObserver(records => {
      for (const r of records) r.addedNodes.forEach(n => { if (n instanceof Element) observer.observe(n, { box: "border-box" }); });
      if (isHiddenEl(el)) return;
      if (pinned()) scrollIfPinned();
      else restore();
    });
    const watch = () => {
      if (scroller !== el) return;
      content = el.querySelector<HTMLElement>(":scope > .col") ?? undefined;
      // Observe the scroller itself (viewport height/width) as well as its content column and blocks.
      observer.observe(el, { box: "border-box" });
      if (content) observer.observe(content, { box: "border-box" });
      const container = content ?? el;
      for (const child of container.children) observer.observe(child, { box: "border-box" });
      blocks.observe(container, { childList: true });
      const dock = el.parentElement?.querySelector<HTMLElement>(":scope > .dock, :scope > .btw-composer-dock") ?? el.nextElementSibling;
      if (dock) observer.observe(dock);
      remember();
    };
    watch();
    queueMicrotask(watch);
    detach = () => {
      cancelAnchorTimers();
      observer.disconnect();
      blocks.disconnect();
      el.removeEventListener("wheel", onWheel);
      el.removeEventListener("touchstart", markIntent);
      el.removeEventListener("touchmove", markIntent);
      el.removeEventListener("touchend", markIntent);
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("pointerup", onPointerUp, true);
      window.removeEventListener("pointercancel", onPointerUp, true);
      window.removeEventListener("keydown", onKey);
      setScrollKeeper(el, undefined);
    };
  };
  if (getOwner()) onCleanup(() => bind(undefined));
  return {
    ref: (el: HTMLDivElement) => bind(el),
    captureAnchor: () => { if (!pinned()) remember(true); },
    settle,
    el: () => scroller,
    /** Reactive: false while the reader is somewhere above the bottom. */
    pinned,
    /** A send by the reader, or "Jump to latest": follow the newest message again. */
    pin: () => { setPinned(true); queueMicrotask(scrollIfPinned); },
    /** Begin an app-driven passage jump (e.g. search hit): suspend bottom-follow and anchor restore while virtual rows mount. */
    beginJump: () => {
      jumping = true;
      setPinned(false);
      anchor = undefined;
    },
    /** Finish an app-driven passage jump, optionally centering `target` and locking it as the active viewport anchor. */
    endJump: (target?: Element | null) => {
      markIntent();
      if (target && scroller && scroller.contains(target)) {
        target.scrollIntoView({ block: "center", behavior: "instant" });
      }
      jumping = false;
      if (scroller) {
        recordGeometry(scroller);
        if (target && scroller.contains(target)) {
          const box = scroller.getBoundingClientRect();
          const row = target.closest(TURN_SELECTOR);
          anchor = {
            el: target,
            top: target.getBoundingClientRect().top,
            row,
            rowTop: row?.getBoundingClientRect().top ?? box.top,
          };
        } else {
          remember();
        }
      }
    },
    scrollIfPinned,
    restoreVisible: () => {
      const el = scroller;
      if (!el || !el.isConnected || isHiddenEl(el)) return;
      if (pinned()) {
        scrollIfPinned();
      } else {
        if (lastTop > 0 && Math.abs(el.scrollTop - lastTop) >= 0.5) {
          el.scrollTop = lastTop;
        }
        restore();
      }
    },
    onScroll: () => {
      const el = scroller;
      if (!el || jumping || isHiddenEl(el)) return;
      const top = el.scrollTop, sh = el.scrollHeight, ch = el.clientHeight, cw = el.clientWidth;
      const colH = content ? content.offsetHeight : 0;
      const gap = sh - top - ch;
      // A collapsing narration can clamp scrollTop before ResizeObserver runs.
      // This is layout, even inside the recent wheel-intent window. Preserve
      // the old anchor until restore has reserved the lost height; remembering
      // the clamped viewport here would silently choose a different message.
      const maxTop = Math.max(0, sh - ch);
      const clamped = !!content && colH < lastColHeight && lastTop > maxTop + 0.5 && Math.abs(top - maxTop) < 1;
      if (!pinned() && content && colH !== lastColHeight && (!intent() || clamped || Math.abs(top - lastTop) < 0.5)) {
        restore();
        return;
      }
      // Sub-pixel jitter is not a move up.
      const resized = Math.abs(sh - lastScrollHeight) >= 1
        || Math.abs(ch - lastClientHeight) >= 1
        || (!!content && colH !== lastColHeight);
      if (!pinned() && !intent() && !selectingText && resized && Math.abs(top - lastTop) < 0.5) {
        restore();
        return;
      }
      const effectiveTop = top > lastTop - 0.5 ? Math.max(top, lastTop) : top;
      const next = scrollEvent({ pinned: pinned(), top: lastTop }, intent() || selectingText, resized, sh, ch, effectiveTop);
      if (next.pinned !== pinned()) setPinned(next.pinned);
      if (next.pinned && (held || (!dragging && !selectingText && gap >= 0.5 && !el.querySelector(".user.editing")))) {
        if (held) reserve(0);
        syncBottom(el);
        return;
      }
      recordGeometry(el, top, sh, ch, cw, colH);
      if (next.pinned) { anchor = undefined; anchorDirty = false; cancelAnchorTimers(); }
      else scheduleRemember();
    },
    /** First paint lands at the bottom: hide the column for the few frames the
     * virtual list needs to mount and measure the tail, instead of showing the top then jumping. */
    landAtBottom: () => {
      const key = o.key();
      if (!scroller || landedFor === key || !pinned()) { landedFor = key; return; }
      landedFor = key;
      const el = scroller;
      el.classList.add("landing");
      // Stop following the moment the reader (or a test) scrolls away during the landing frames.
      const land = () => { if (pinned()) syncBottom(el); };
      land();
      // rAF can be throttled (background window, headless WebKit): never leave the thread hidden.
      let shown = false;
      const show = () => { if (shown) return; shown = true; land(); el.classList.remove("landing"); };
      const fallback = setTimeout(show, 80);
      requestAnimationFrame(() => { land(); requestAnimationFrame(() => { clearTimeout(fallback); show(); }); });
    },
    /** Kept for call-site symmetry; `ref` now attaches and cleans up observers per element. */
    observe: () => {},
  };
}
