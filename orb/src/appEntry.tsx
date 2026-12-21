import { accountHandoff, bootstrapDesktopRuntime, connectionVersion, refreshCurrentUser, getJwt, setTransportBridgeEnabled } from "./api";
import { getDemoConfig, initDemoMode, isDemoMode } from "./demo/demoMode";
import { Show, Suspense, createEffect, lazy, on } from "solid-js";
import { render } from "solid-js/web";
import App from "./App";
import { Toaster } from "./toast";

const FindBar = lazy(() => import("./FindBar").then((m) => ({ default: m.FindBar })));
import "./styles.css";
import { startDiagnostics } from "./diagnostics";
import { hydrateTranscriptFromDisk } from "./missionCache";
import { loadPersistedSidebar } from "./persistentCache";
import { historyScope } from "./resourceCache";

let viewportZoomGuarded = false;
/**
 * WPE WebKit 2.54 under fractional `pageZoomFactor` (e.g. 1.6x Wayland HiDPI) scales
 * `Element.prototype.scrollBy` / `scrollTo` deltas differently between the composited paint layer
 * and `RenderBox.scrollTop`, desyncing `:hover` / selection hit-testing and scrolling the painted
 * layer past `y = 0` to blank black when scrolling up long `/btw` or transcript threads.
 * Routing instant `scrollBy` and `scrollTo` through `scrollLeft`/`scrollTop` keeps paint and layout aligned.
 */
export function installWebKitZoomScrollByFix(
  proto?: { scrollBy?: typeof Element.prototype.scrollBy; scrollTo?: typeof Element.prototype.scrollTo },
  isWebKit?: boolean,
) {
  const target = proto ?? (typeof Element !== "undefined" ? Element.prototype : undefined);
  const active = isWebKit ?? (typeof window !== "undefined" && ("webkit" in window || /AppleWebKit/i.test(navigator.userAgent)));
  if (!target || !active) return;
  const remainders = new WeakMap<object, { rx: number; ry: number; lx: number; ly: number; sx: number; sy: number }>();
  const stepAxis = (el: Element, axis: "x" | "y", delta: number) => {
    if (!delta) return;
    const sign = delta > 0 ? 1 : -1;
    let rem = remainders.get(el);
    if (!rem) {
      rem = { rx: 0, ry: 0, lx: el.scrollLeft, ly: el.scrollTop, sx: 0, sy: 0 };
      remainders.set(el, rem);
    }
    if (axis === "y") {
      const cur = el.scrollTop;
      if (Math.abs(cur - rem.ly) > 0.01 || (rem.sy !== 0 && rem.sy !== sign)) rem.ry = 0;
      rem.sy = sign;
      const total = rem.ry + delta;
      el.scrollTop = cur + total;
      const next = el.scrollTop;
      const sh = (el as HTMLElement).scrollHeight;
      const ch = (el as HTMLElement).clientHeight;
      const hitEdge =
        (delta < 0 && next <= 0) ||
        (delta > 0 && typeof sh === "number" && typeof ch === "number" && sh > 0 && next + ch >= sh - 0.5);
      rem.ry = hitEdge ? 0 : total - (next - cur);
      rem.ly = next;
    } else {
      const cur = el.scrollLeft;
      if (Math.abs(cur - rem.lx) > 0.01 || (rem.sx !== 0 && rem.sx !== sign)) rem.rx = 0;
      rem.sx = sign;
      const total = rem.rx + delta;
      el.scrollLeft = cur + total;
      const next = el.scrollLeft;
      const sw = (el as HTMLElement).scrollWidth;
      const cw = (el as HTMLElement).clientWidth;
      const hitEdge =
        (delta < 0 && next <= 0) ||
        (delta > 0 && typeof sw === "number" && typeof cw === "number" && sw > 0 && next + cw >= sw - 0.5);
      rem.rx = hitEdge ? 0 : total - (next - cur);
      rem.lx = next;
    }
  };
  const origBy = target.scrollBy;
  if (!(origBy as { __orbSubpixelScrollSafe?: boolean } | undefined)?.__orbSubpixelScrollSafe) {
    const patchedBy = function (this: Element, a?: ScrollToOptions | number, b?: number) {
      if (typeof a === "number") {
        if (a) stepAxis(this, "x", a);
        if (b) stepAxis(this, "y", b);
        return;
      }
      if (a && typeof a === "object" && a.behavior !== "smooth") {
        if (a.left) stepAxis(this, "x", a.left);
        if (a.top) stepAxis(this, "y", a.top);
        return;
      }
      if (a !== undefined && origBy) (origBy as (this: Element, opts?: ScrollToOptions) => void).call(this, a);
    } as typeof Element.prototype.scrollBy & { __orbZoomSafe?: boolean; __orbSubpixelScrollSafe?: boolean };
    patchedBy.__orbZoomSafe = true;
    patchedBy.__orbSubpixelScrollSafe = true;
    target.scrollBy = patchedBy;
  }
  const origTo = target.scrollTo;
  if (origTo && !(origTo as { __orbSubpixelScrollSafe?: boolean }).__orbSubpixelScrollSafe) {
    const patchedTo = function (this: Element, a?: ScrollToOptions | number, b?: number) {
      if (typeof a === "number") {
        this.scrollLeft = a;
        if (b !== undefined) this.scrollTop = b;
        remainders.delete(this);
        return;
      }
      if (a && typeof a === "object" && a.behavior !== "smooth") {
        if (a.left !== undefined) this.scrollLeft = a.left;
        if (a.top !== undefined) this.scrollTop = a.top;
        remainders.delete(this);
        return;
      }
      if (a !== undefined) (origTo as (this: Element, opts?: ScrollToOptions) => void).call(this, a);
    } as typeof Element.prototype.scrollTo & { __orbZoomSafe?: boolean; __orbSubpixelScrollSafe?: boolean };
    patchedTo.__orbZoomSafe = true;
    patchedTo.__orbSubpixelScrollSafe = true;
    target.scrollTo = patchedTo;
  }
}

function guardViewportPinchZoom() {
  installWebKitZoomScrollByFix();
  void import("./selectionAutoscroll").then((m) => m.installSelectionAutoscroll());
  if (viewportZoomGuarded || typeof window === "undefined") return;
  viewportZoomGuarded = true;
  // Keep unhandled trackpad pinch gestures from magnifying the app's visual viewport;
  // interactive diagram/image/PDF stages handle ctrl+wheel and GestureEvents first.
  const preventZoom = (e: Event) => e.preventDefault();
  window.addEventListener("wheel", (e) => { if (e.ctrlKey) e.preventDefault(); }, { passive: false });
  window.addEventListener("gesturestart", preventZoom, { passive: false });
  window.addEventListener("gesturechange", preventZoom, { passive: false });
  window.addEventListener("gestureend", preventZoom, { passive: false });
  window.addEventListener("touchmove", (e) => { if (e.touches.length > 1) e.preventDefault(); }, { passive: false });
}

async function preloadFrameZeroCache(): Promise<void> {
  if (!getJwt()) return;
  const scope = historyScope();
  const tasks: Promise<unknown>[] = [loadPersistedSidebar(scope).catch(() => null)];
  try {
    const saved = typeof localStorage !== "undefined" ? localStorage.getItem("orb.selectedConversation") : null;
    if (saved && saved.startsWith("m:")) {
      const mid = saved.slice(2).trim();
      if (mid) tasks.push(hydrateTranscriptFromDisk(mid, { syncBump: true }).catch(() => undefined));
    }
  } catch {
    /* ignore storage unavailability */
  }
  await Promise.all(tasks);
}

export async function mountApp(root: HTMLElement): Promise<void> {
  guardViewportPinchZoom();
  startDiagnostics();
  initDemoMode();
  if (isDemoMode()) {
    const cfg = getDemoConfig();
    await import("./demo/demoTransport");
    if (cfg.btw) {
      const { hintSideQuestionOpen, sideQuestionKey } = await import("./sideQuestionStorage");
      const defaultId = cfg.preset === "stress" ? "demo-stress-scroll" : "demo-verity-001";
      hintSideQuestionOpen(sideQuestionKey(defaultId));
    }
    root.replaceChildren();
    render(() => <><App /><Suspense><FindBar /></Suspense><Toaster /></>, root);
    return;
  }
  setTransportBridgeEnabled(true);
  if (accountHandoff()) {
    await bootstrapDesktopRuntime();
    const { BackendTab } = await import("./Settings");
    root.replaceChildren();
    render(() => {
      createEffect(on(connectionVersion, () => { void refreshCurrentUser(true); }));
      return <main class="s-body settings-body">
        <div class="s-inner"><h2>Account</h2>
          <Show when={connectionVersion() + 1} keyed>{(_version) => <BackendTab standalone />}</Show>
        </div>
        <Toaster />
      </main>;
    }, root);
    return;
  }
  // Preload IndexedDB in parallel when web credentials are already in localStorage,
  // then ensure any connection restored from `desktop_bootstrap` also hydrates frame-0 cache.
  await Promise.all([bootstrapDesktopRuntime(), preloadFrameZeroCache()]);
  await preloadFrameZeroCache();
  void import("./sessionRenewal").then((m) => m.startSessionKeeper()).catch(() => undefined);
  root.replaceChildren();
  render(() => <><App /><Suspense><FindBar /></Suspense><Toaster /></>, root);
}
