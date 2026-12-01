import { accountHandoff, bootstrapDesktopRuntime, connectionVersion, refreshCurrentUser, getJwt, setTransportBridgeEnabled } from "./api";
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
function guardViewportPinchZoom() {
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
