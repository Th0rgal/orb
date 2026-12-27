# Prose Scroll & Selection Contract (`/btw`, Transcript & WPE WebView)

This specification defines the cross-layer invariants linking WebKit's composited paint, DOM
hit-testing, floating composer overlays, `pinnedScroll` scroll ownership, and `LeanUI.WebView`
(`WpeShell.lean` ↔ `orb-webview-host`) pointer state.

## Why Previous Unit & DOM-Only Tests Missed These Failures

1. **DOM-vs-Paint split under fractional `pageZoomFactor` (`1.6x` at `scale120 = 192`):**
   WebKit 2.54's `Element.prototype.scrollBy({ behavior: 'instant' })` updated `RenderBox::scrollTop`
   by `1×` (so DOM-only assertions comparing `:hover` with `document.elementFromPoint` agreed with
   themselves!) while shifting the composited `GraphicsLayer` texture by `1.6×`, blanking pixels on
   upward scroll and displacing painted glyphs hundreds of pixels from DOM hit-testing/selection.
2. **Sibling overlay hit-test escape (`.btw-composer-dock` / `.dock`):**
   Full-height prose scrollers (`.btw-thread`, `.scroll`) extend behind a floating bottom composer
   dock that follows the scroller in DOM order. Because the scroller spans `0 .. windowHeight`,
   WebKit's native `AutoscrollController` never saw `clientY > scrollerRect.bottom`, and dragging a
   selection downward into the composer band hit-tested `.btw-composer-dock`, snapping DOM
   `Selection` across every off-screen turn to EOF.
3. **Scroll-owner interference during active selection (`selectingText`):**
   `createPinnedScroll` paused `scrollIfPinned` on `pointerdown`, yet left `restore()`, `settle()`,
   and `onScroll`'s bottom-snap unguarded — yanking `scrollTop` back to `scrollHeight` whenever
   selection autoscroll moved upward within `NEAR` (`24 px`) of the bottom.
4. **Cross-process button-state non-conservation (`WpeShell` ↔ `host_input.c` ↔ `WebKit`):**
   Clearing held button masks on `pointerLeave`, `windowFocus false`, or resize without dispatching
   `WPE_EVENT_POINTER_UP` left `WebKit::EventHandler::m_mousePressed` stuck `true` (phantom drag
   selection on re-entry), while suppressing pointer replay during held primary drags prevented
   two-finger trackpad scrolling from extending an active selection.

---

## Human Spec Card

- **Repositories & pins:**
  - `Th0rgal/lean-ui` @ `e795403afdc2da85310b4ed642d4ef5dc7fbb327`
    (`lean/LeanUI/Spec/PointerInputSpec.lean`, `webview-host/{host_input.c,host_view.c,test_host.c}`)
  - `Th0rgal/orb`
    (`lean/OrbDesktop/OrbDesktop/Spec/WpeSelectionScroll.lean`, `lean/OrbDesktop/OrbDesktop/WpeShell.lean`,
    `orb/src/selectionAutoscroll.ts`, `orb/src/mission/pinnedScroll.ts`, `orb/src/appEntry.tsx`)

| Requirement | Declaration / Gate | Status |
| --- | --- | --- |
| Floating dock clips selection hit-testing `< dockTop` and triggers downward autoscroll `> 0` | `OrbDesktop.Spec.WpeSelectionScroll.dock_overlay_clamps_selection_and_autoscrolls_down` | `kernel-checked` (`audit-spec` tight) |
| Unclipped dock mutant escapes into `[dockTop, bottom]` with `0` autoscroll | `OrbDesktop.Spec.WpeSelectionScroll.mutant_unclipped_dock_escapes_into_composer_band` | `counterexample/mutant-refuted` |
| Layout/stream growth during `selectingText = true` leaves `scrollTop` invariant | `OrbDesktop.Spec.WpeSelectionScroll.streaming_growth_preserves_scrollTop_during_selection` | `kernel-checked` (`audit-spec` tight) |
| Upward selection autoscroll from bottom (`gap < NEAR`) unpins without bottom snap-back | `OrbDesktop.Spec.WpeSelectionScroll.upward_selection_autoscroll_unpins_without_bottom_snap` + `mutant_unprotected_onScroll_snaps_upward_selection_back_to_bottom` | `kernel-checked` + `mutant-refuted` |
| Focus loss / resize / pointer leave releases held buttons in both host and WebKit | `LeanUI.Spec.PointerInputSpec.focus_out_conserves_primary_release` + `mutant_silent_focus_clear_wedges_webkit_primary` + `WpeShell.webButtonsToReleaseOnLeave` | `kernel-checked` + `executable-reproduced` (`test_host.c`) |
| Wheel/scripted scroll while `BUTTON1` is held extends WebKit drag selection | `LeanUI.Spec.PointerInputSpec.scroll_settled_extends_primary_drag_and_preserves_hover` + `WpeShell.hoverReplayAt?` | `kernel-checked` + `executable-reproduced` (`test_host.c`) |
| `1.6×` fractional zoom upward scroll keeps composited RGBA pixels lit | `webview-host/test_host.c` (`lit_px > 200` on exported `ORB_WV_FRAME`) + `orb/tests/btw-paint.browser.spec.ts` | `executable-reproduced` |

- **Positive trace witness:** Start at `scrollTop = 2000` in a 300-line `/btw` thread (`1.6×` scale,
  `dockTop = 873 CSS px`), press `BTN_LEFT` on `Line 78`, drag downward into `.btw-composer-dock`
  (`y = 944 CSS px`) for `500 ms` → `scrollTop` advances monotonically (`2000 → 3184`) and
  `Selection` spans `Line 78 .. Line 119` (42 contiguous lines, never jumping to `Line 299`).
- **Outside scope / TCB:** WebKit's internal glyph shaping and `caretRangeFromPoint` character
  boundary inside individual ligatures remain in the WPE WebKit 2.54 TCB, verified empirically via
  `orb-webview-host.tests.e2e` pixel + DOM probes rather than modeled in Lean.

When the inline side-question panel mounts in the composer dock, settle
the parent transcript before yielding to the next task. A pinned transcript
must have at most two pixels of bottom gap even on the first frame with the
panel visible. Keep a reader's existing anchor when unpinned. The /btw
case in send-fluidity.browser.spec.ts samples the parent across lazy mount.

### Streaming formatted prose

In both the transcript and /btw, appending later Markdown blocks must preserve
the native selection inside an unchanged formatted paragraph. In
`Markdown.tsx`, `renderBlockSlot` keeps the inline nodes when the block kind,
text and inline hydration state are stable. Changed text and worker completion
must still render. The /btw regression in `markdown.test.tsx` selects plain
text, bold text and a wrapped suffix, then appends a list. Replacing the
inline nodes leaves only the plain prefix selected.
