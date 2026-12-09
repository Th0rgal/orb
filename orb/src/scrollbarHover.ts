/** Native overlay scrollbars in WKWebView can stay hidden despite thumb CSS.
 * Keep native scrolling, but draw and drag a thumb whose visibility we own. */
export function trackScrollbarHover() {
  const thumb = document.createElement('div');
  thumb.className = 'transcript-scroll-thumb';
  thumb.setAttribute('aria-hidden', 'true');
  document.body.append(thumb);
  let current: HTMLElement | null = null;
  let pointer: {x: number; y: number} | null = null;
  let scrollUntil = 0;
  let hideTimer: ReturnType<typeof setTimeout> | undefined;
  // Keep the bottom visible when a page's viewport changes, even after its
  // overlay thumb fades. Reading elsewhere leaves native scrolling in charge.
  let page: HTMLElement | null = null;
  let pageAtBottom = false;
  const atBottom = (el: HTMLElement) => el.scrollHeight - el.clientHeight - el.scrollTop <= 2;
  const pageResize = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(() => {
    if (!page?.isConnected) { pageResize?.disconnect(); page = null; return; }
    if (pageAtBottom && !drag) page.scrollTop = page.scrollHeight;
    pageAtBottom = atBottom(page);
    if (current === page) draw();
  });
  const selector = '.scroll, .btw-thread, .page, .s-body, .file-view > .md';
  const canScrollY = (el: HTMLElement) => {
    if (!el.isConnected || el.clientHeight <= 0 || el.scrollHeight <= el.clientHeight + 1) return false;
    const ov = getComputedStyle(el).overflowY;
    return !ov || ov === 'auto' || ov === 'scroll' || ov === 'overlay';
  };
  const nearEdge = (el: HTMLElement) => {
    const r = el.getBoundingClientRect();
    return !!pointer && pointer.x >= r.right - 48 && pointer.x <= r.right && pointer.y >= r.top && pointer.y <= r.bottom;
  };
  let drag: {pointer: number; y: number; top: number; ratio: number; track: number; trackTop: number; width: number; grabFraction: number} | null = null;
  const clear = () => { if (drag) return; current = null; thumb.hidden = true; thumb.classList.remove('hovered'); };
  const geometry = () => {
    if (!current || !canScrollY(current)) return null;
    const rect = current.getBoundingClientRect();
    const sib = current.nextElementSibling;
    const dockTop = sib?.matches('.dock, .btw-composer-dock') ? sib.getBoundingClientRect().top : Infinity;
    const hasDock = dockTop < rect.bottom && dockTop > rect.top + 48;
    const bottom = hasDock ? dockTop : rect.bottom;
    const track = Math.max(0, bottom - rect.top - 8);
    const height = Math.min(track, Math.max(32, track * current.clientHeight / current.scrollHeight));
    return {rect, bottom, hasDock, track, height, travel: track - height, range: current.scrollHeight - current.clientHeight};
  };
  // The thumb lives on <body> above everything, so it must not be drawn for a scroller
  // that another surface covers (the conversation under a full-width side panel): it
  // would float over that surface. A scroller counts as covered when none of several
  // points along its gutter belong to it. The composer dock only overlaps the bottom.
  const covered = (el: HTMLElement) => {
    if (typeof document.elementFromPoint !== 'function') return false;
    const r = el.getBoundingClientRect();
    const hits = [0.1, 0.3, 0.5]
      .map(f => document.elementFromPoint(r.right - 6, r.top + r.height * f))
      .filter((hit): hit is Element => !!hit && hit !== thumb);
    return hits.length > 0 && hits.every(hit => !el.contains(hit));
  };
  const draw = () => {
    const g = geometry();
    if (!g || (!drag && covered(current!))) { clear(); return; }
    thumb.hidden = false;
    const left = g.rect.right - 11;
    const top = g.rect.top + 4 + g.travel * Math.max(0, Math.min(1, current!.scrollTop / g.range));
    Object.assign(thumb.style, {left: `${left}px`, top: `${top}px`, height: `${g.height}px`});
    // Explicit hit testing also works when revealing/repositioning the thumb
    // underneath a stationary pointer, where WebKit may retain stale :hover.
    const fadeStart = g.hasDock ? g.bottom - 12 - top : g.rect.bottom - 80 - top;
    const fadeEnd = g.hasDock ? g.bottom - 2 - top : g.rect.bottom - 4 - top;
    const mask = `linear-gradient(to bottom, #000 ${Math.max(0, fadeStart)}px, transparent ${Math.max(1, fadeEnd)}px)`;
    thumb.style.maskImage = mask;
    thumb.style.webkitMaskImage = mask;
    thumb.classList.toggle('hovered', !!pointer && pointer.x >= left && pointer.x <= left + 8 && pointer.y >= top && pointer.y <= top + g.height);
  };
  const move = (event: PointerEvent) => {
    pointer = {x: event.clientX, y: event.clientY};
    if (drag && current) {
      if (event.pointerId !== drag.pointer) return;
      const g = geometry();
      if (g && g.travel > 0) {
        const grab = drag.grabFraction * g.height;
        // A window resize changes the physical track. Re-anchor the grip to
        // the new track. Content-only virtualization retains drag sensitivity.
        if (drag.track !== g.track || drag.trackTop !== g.rect.top || drag.width !== g.rect.width) {
          drag.track = g.track;
          drag.trackTop = g.rect.top;
          drag.width = g.rect.width;
          drag.y = g.rect.top + 4 + grab;
          drag.top = 0;
          drag.ratio = g.range / g.travel;
        }
        const base = drag.top + (event.clientY - drag.y) * drag.ratio;
        const minY = g.rect.top + 4 + grab;
        const maxY = g.bottom - 4 - (g.height - grab);
        if (event.clientY <= minY) {
          current.scrollTop = 0;
        } else if (event.clientY >= maxY) {
          const target = current;
          target.scrollTop = target.scrollHeight - target.clientHeight;
          if (typeof requestAnimationFrame === 'function') {
            const activeDrag = drag;
            requestAnimationFrame(() => {
              if (current !== target || drag !== activeDrag || !pointer) return;
              const latest = geometry();
              if (latest && pointer.y >= latest.bottom - 4 - latest.height * (1 - activeDrag.grabFraction)) {
                target.scrollTop = latest.range;
              }
            });
          }
        } else if (event.clientY > drag.y && maxY - event.clientY < 64 && base < g.range) {
          const t = 1 - (maxY - event.clientY) / 64;
          current.scrollTop = base + (g.range - base) * (t * t);
        } else {
          current.scrollTop = base;
        }
      }
      draw(); return;
    }
    if (event.pointerType === 'touch') { clear(); return; }
    // Hit-test geometry: the native gutter may target the window rather than
    // the scroller, and the composer can overlap the bottom of the transcript.
    const candidates = Array.from(document.querySelectorAll<HTMLElement>(selector));
    const next = candidates.reverse().find(el => {
      const r = el.getBoundingClientRect();
      return canScrollY(el) && event.clientX >= r.right - 48 && event.clientX <= r.right && event.clientY >= r.top && event.clientY <= r.bottom;
    }) ?? null;
    if (next) current = next;
    else if (Date.now() >= scrollUntil) { clear(); return; }
    if (current) draw();
  };
  const down = (event: PointerEvent) => {
    const g = geometry();
    if (!current || event.button !== 0 || !g || g.travel <= 0) return;
    event.preventDefault();
    const thumbTop = g.rect.top + 4 + g.travel * Math.max(0, Math.min(1, current.scrollTop / g.range));
    const grab = Math.max(0, Math.min(g.height, event.clientY - thumbTop));
    // Virtualized turns can change scrollHeight while dragging. Recomputing
    // this ratio would amplify the entire pointer delta on every resize.
    drag = {pointer: event.pointerId, y: event.clientY, top: current.scrollTop, ratio: g.range / g.travel, track: g.track, trackTop: g.rect.top, width: g.rect.width, grabFraction: grab / g.height};
    thumb.setPointerCapture(event.pointerId);
    thumb.classList.add('dragging');
  };
  const up = (event: PointerEvent) => {
    if (!drag || event.pointerId !== drag.pointer) return;
    drag = null; thumb.classList.remove('dragging');
    if (thumb.hasPointerCapture(event.pointerId)) thumb.releasePointerCapture(event.pointerId);
    move(event);
  };
  const leave = (event: PointerEvent) => { if (!event.relatedTarget) clear(); };
  const blur = () => { pointer = null; drag = null; thumb.classList.remove('dragging'); clear(); };
  const redraw = () => { if (current) draw(); };
  // A click or key can open a surface over the scroller without any pointer movement
  // or scroll (the side-question button sits at the window's right edge, where the
  // thumb is kept alive). Re-check once the resulting layout has settled.
  const settle = () => {
    if (!current || typeof requestAnimationFrame !== 'function') return;
    requestAnimationFrame(() => requestAnimationFrame(redraw));
  };
  const scrolling = (event: Event) => {
    const target = event.target;
    if (!(target instanceof HTMLElement) || !target.matches(selector)) return;
    if (target.matches('.page')) {
      if (page !== target) {
        pageResize?.disconnect();
        page = target;
        pageResize?.observe(page);
      }
      pageAtBottom = atBottom(target);
    }
    if (!drag) current = target;
    scrollUntil = Date.now() + 900;
    clearTimeout(hideTimer);
    draw();
    hideTimer = setTimeout(() => {
      if (!drag && current && !nearEdge(current)) clear();
    }, 900);
  };
  thumb.hidden = true;
  thumb.addEventListener('pointerdown', down);
  document.addEventListener('pointermove', move, {passive: true, capture: true});
  document.addEventListener('pointerup', up, true);
  document.addEventListener('pointercancel', up, true);
  document.addEventListener('pointerout', leave, {passive: true});
  document.addEventListener('scroll', scrolling, {passive: true, capture: true});
  document.addEventListener('click', settle, {passive: true, capture: true});
  document.addEventListener('keyup', settle, {passive: true, capture: true});
  window.addEventListener('resize', redraw);
  window.addEventListener('blur', blur);
  return () => {
    document.removeEventListener('click', settle, true);
    document.removeEventListener('keyup', settle, true);
    clearTimeout(hideTimer);
    pageResize?.disconnect();
    thumb.remove();
    document.removeEventListener('pointermove', move, true);
    document.removeEventListener('pointerup', up, true);
    document.removeEventListener('pointercancel', up, true);
    document.removeEventListener('pointerout', leave);
    document.removeEventListener('scroll', scrolling, true);
    window.removeEventListener('resize', redraw);
    window.removeEventListener('blur', blur);
  };
}
