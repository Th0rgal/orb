import { createResource, createSignal, onCleanup, Show } from "solid-js";
import { api, connectionVersion, isConnected } from "./api";
import { buildSkew, buildSkewMessage, stampNumber, type BuildStamp } from "./buildSkew";
import { CloseIcon } from "./icons";
import { swallow } from "./log";

/** This bundle's own stamp, baked in by vite.config.ts (DebugInfo's BUNDLE_BUILD, read
 * here directly so the Settings chunk stays out of startup). */
export const CLIENT_STAMP: BuildStamp = {
  sha: import.meta.env.VITE_ORB_BUILD ?? null,
  time: stampNumber(import.meta.env.VITE_ORB_BUILD_TIME),
  commits: stampNumber(import.meta.env.VITE_ORB_BUILD_COMMITS),
};

const RECHECK_MS = 30 * 60 * 1000;

async function coreStamp(): Promise<BuildStamp | null> {
  if (!isConnected()) return null;
  try {
    // Core says how far behind this build is when the bundle has no commit count (Nix).
    const query = CLIENT_STAMP.sha && /^[0-9a-f]{7,40}$/i.test(CLIENT_STAMP.sha) ? `?client_build=${CLIENT_STAMP.sha.toLowerCase()}` : "";
    const health = await api<{ build?: unknown; build_time?: unknown; build_commits?: unknown; client_commits_behind?: unknown }>(`/api/health${query}`);
    const behind = health?.client_commits_behind;
    return {
      sha: typeof health?.build === "string" ? health.build : null,
      time: stampNumber(health?.build_time),
      commits: stampNumber(health?.build_commits),
      clientCommitsBehind: typeof behind === "number" && Number.isSafeInteger(behind) && behind >= 0 ? behind : null,
    };
  } catch (error) { swallow("buildSkew.health")(error); return null; }
}

/**
 * A quiet title-bar note when this app is far behind the Core it talks to
 * (docs/specs/version-skew.md). Never a modal; dismissed until Core's build changes.
 */
export function BuildSkewNotice() {
  const [tick, setTick] = createSignal(0);
  const timer = setInterval(() => setTick((n) => n + 1), RECHECK_MS);
  onCleanup(() => clearInterval(timer));
  const [core] = createResource(() => `${connectionVersion()}:${tick()}`, coreStamp);
  const [dismissed, setDismissed] = createSignal<string | null>(null);
  const skew = () => {
    const stamp = core.latest;
    if (!stamp || (stamp.sha && stamp.sha === dismissed())) return null;
    return buildSkew(CLIENT_STAMP, stamp);
  };
  return <Show when={skew()}>{(s) => (
    <div class="build-skew" role="status" title={buildSkewMessage(s())}>
      <span class="build-skew-dot" aria-hidden="true" />
      <span class="build-skew-text">{s().reason === "commits" ? `${s().commitsBehind} commits behind server` : "Older than server"}</span>
      <span class="sr-only">{buildSkewMessage(s())}</span>
      <button class="icon-btn sm" aria-label="Dismiss update notice" onClick={() => setDismissed(core.latest?.sha ?? null)}><CloseIcon size={12} /></button>
    </div>
  )}</Show>;
}
