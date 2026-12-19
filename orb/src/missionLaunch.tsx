import { isRecord, readJson, writeJson } from "./storage";
import { isAutoManagedTarget, missionNode, nodeLabel } from "./machines/nodes";
import { REMOTE_PROXY_HARNESSES } from "./harnesses";
import { canForceSlot, hasFailureTerminalReason, isQueued, missionActivity, missionPresentation, queueWaitLabel, remoteJobFailed } from "./missionStatus";
import type { DraftImage } from "./imageAttachments";
import { isQuotaWait } from "./continuations";
import { remoteContinuation } from "./remoteContinuation";
import { missionClientLabel } from "./thisDevice";
import { ErrorNotice, isNonResumableError } from "./ErrorNotice";
import { Show, Suspense, lazy, type JSX } from "solid-js";
import { ApiError, getApiUrl, isClientPlacement, openExternalUrl, RequestTimeoutError, type Mission, type RemoteLaunchCapability, type RemoteNodesResponse } from "./api";
import { isAntigravityVerificationText, LOCAL_ANTIGRAVITY_VERIFY_URL } from "./accountAction";
import { goalObjective, GoalTag, remoteGoalSupport, REMOTE_GOAL_UNSUPPORTED } from "./goal";
import type { StreamItem } from "./Transcript";

const LazyQuotaResetAction = lazy(() => import("./SubscriptionResetDialog").then(m => ({ default: m.QuotaResetAction })));

export type LaunchReceipt = { messageKey?:string; prompt: string; images?: DraftImage[]; nodeId: string; destination: string; replacement?: boolean };
const receiptKey = (id: string) => `orb.launch:${getApiUrl()}:${id}`;
const receipts = new Map<string, LaunchReceipt>();
export function rememberLaunch(id: string, receipt: LaunchReceipt) {
  receipts.set(receiptKey(id), receipt);
  try { sessionStorage.setItem(receiptKey(id), JSON.stringify(receipt)); } catch { /* memory receipt still works */ }
}
export function recalledLaunch(id: string): LaunchReceipt | undefined {
  const cached = receipts.get(receiptKey(id));
  if (cached) return cached;
  try { return JSON.parse(sessionStorage.getItem(receiptKey(id)) ?? "null") ?? undefined; } catch { return undefined; }
}
export const isAdministrationNode = (node: { id: string; labels?: string[] }) => node.id === "dgx-spark-admin" && node.labels?.includes("administration") === true && node.labels.includes("manual-only");


/** "Grok 4.6" next to harness "Grok" → "4.6". */
export function dockModelLabel(harnessName: string, modelLabel: string): string {
  const h = harnessName.trim();
  if (!h) return modelLabel;
  const rest = modelLabel.replace(new RegExp(`^${h.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\s+`, "i"), "").trim();
  return rest || modelLabel;
}
// Auto-placed remote missions name their node only on the current job. Between
// two jobs that field is empty and workspace_name is the host's bookkeeping
// workspace, so the label flipped to "host". Remember the last node per mission.
const LAST_NODE_KEY = "orb.mission-node:v1";
function lastNodes(): Record<string, string> {
  return readJson<Record<string, string>>(LAST_NODE_KEY, {}, isRecord);
}
export function rememberMissionNode(id: string, node: string) {
  const nodes = lastNodes();
  if (nodes[id] === node) return;
  delete nodes[id]; nodes[id] = node;
  const keys = Object.keys(nodes);
  for (const key of keys.slice(0, Math.max(0, keys.length - 500))) delete nodes[key];
  writeJson(LAST_NODE_KEY, nodes);
}
export function lastMissionNode(id: string | undefined): string | undefined {
  return id ? lastNodes()[id] : undefined;
}
export function missionDestination(mission: Mission | null, receipt?: LaunchReceipt) {
  const destination = mission?.machine_transfer?.destination;
  if (destination) return destination.kind === "core" ? "Core" : destination.kind === "client" ? missionClientLabel({ id: mission?.id, placement_kind: `client:${destination.id}` }) ?? "This computer" : nodeLabel(destination.id);
  if (receipt?.nodeId === "local") return "This computer";
  if (isClientPlacement(mission)) return missionClientLabel(mission) ?? "This computer";
  // Server-owned remote placement or the accepted selection takes precedence
  // over workspace_name, which can still name the host's bookkeeping workspace.
  const node = missionNode(mission);
  if (node && mission?.id) rememberMissionNode(mission.id, node);
  return nodeLabel(node ?? receipt?.nodeId ?? lastMissionNode(mission?.id) ?? (mission?.workspace_name?.trim() || (mission ? "core" : "Loading machine…")));
}
export function initialPrompt(mission: Mission | null, receipt?: LaunchReceipt): string | undefined {
  if (receipt?.prompt) return receipt.prompt;
  const user = mission?.history?.find(entry => entry.role === "user");
  if (user?.content) return user.content;
  if (mission?.goal_mode && mission.goal_objective) return `/goal ${mission.goal_objective.replace(/^\/goal\s+/, "")}`;
}
export function withInitialPrompt(items: StreamItem[], mission: Mission | null, receipt?: LaunchReceipt, awaiting?: boolean): StreamItem[] {
  // The placeholder represents the initial user turn only. The first real user
  // event replaces it, even if backend normalization changed the stored text.
  // Subsequent real repeated messages are never deduplicated by text.
  const prompt = initialPrompt(mission, receipt);
  const first = items.findIndex(item => item.kind === "user");
  const continuation = remoteContinuation(first >= 0 && items[first].kind === "user" ? items[first].text : mission?.history?.find(entry => entry.role === "user")?.content ?? "");
  if (continuation) {
    const expanded: StreamItem[] = continuation.map((entry, index) => entry.role === "user"
      ? {kind:"user", key:`continuation:${mission?.id}:${index}`, text:entry.content}
      : {kind:"text", key:`continuation:${mission?.id}:${index}`, text:entry.content, live:false});
    return first < 0 ? [...expanded, ...items] : [...items.slice(0, first), ...expanded, ...items.slice(first + 1)];
  }
  const key = receipt?.messageKey ?? `initial:${mission?.id ?? "launch"}`;
  const initialAt = mission?.created_at || undefined;
  if (first < 0) {
    if ((awaiting || items.length === 0) && mission?.history && mission.history.length > 1) {
      const seeded: StreamItem[] = [];
      let usedInitialKey = false;
      mission.history.forEach((entry, index) => {
        if (!entry.content) return;
        if (entry.role === "user") {
          const isFirst = !usedInitialKey;
          usedInitialKey = true;
          seeded.push({ kind: "user", key: isFirst ? key : `history:${mission.id}:${index}`, text: entry.content, ...(isFirst && initialAt ? { at: initialAt } : {}), ...(isFirst && receipt?.images ? { images: receipt.images } : {}) });
        } else if (entry.role === "assistant") {
          seeded.push({ kind: "text", key: `history:${mission.id}:${index}`, text: entry.content, live: false });
        }
      });
      if (seeded.length) return [...seeded, ...items];
    }
    return prompt ? [{kind:"user",key,text:prompt,images:receipt?.images,...(initialAt ? { at: initialAt } : {})}, ...items] : items;
  }
  // Keep the initial user turn mounted when its canonical event arrives so
  // reconciling turns never tears down the top of the transcript.
  return (receipt || prompt) ? items.map((item,index) => index === first ? {...item,key,...(item.kind === "user" && !item.at && initialAt ? { at: initialAt } : {}),...(receipt?.replacement && item.kind === "user" ? {text:receipt.prompt} : {})} : item) : items;
}
export const TYPED_LAUNCH_UNSUPPORTED = "This backend does not support structured remote launches. Update the connected backend to enable them. Your draft and selection are kept; no mission was submitted.";
export function nativeLaunchWarning(reason?: string): string | undefined {
  if (reason === "native_owner_executor_unavailable")
    return "The isolated workspace executor for this enrolled Antigravity account is unavailable. Choose another machine to start a mission.";
  if (reason === "native_owner_enrollment_required")
    return "This node needs an enabled Antigravity account. Check its enrollment in provider settings or choose another machine.";
}

export type RemoteSupport = "supported" | "unsupported" | "unknown";
/** Whether the server has confirmed typed remote launches for a harness id. Nothing is assumed until it does. */
export function remoteHarnessSupport(capability: RemoteLaunchCapability | null | undefined, backend: string): RemoteSupport {
  if (!capability || capability.typed !== true || !Array.isArray(capability.harnesses)) return "unknown";
  return capability.harnesses.includes(backend) ? "supported" : "unsupported";
}
/**
 * Pre-POST check against the fresh `GET /api/remote-nodes` answer. Returns the
 * user-facing refusal, or null when the server has confirmed the launch can be
 * accepted. Only harness support and proxy reachability are checked here;
 * model validation and provisioning stay on the typed server path.
 */
export function remoteLaunchPreflight(fleet: RemoteNodesResponse, nodeId: string, pick: { backend: string; model: string }, harnessName: (id: string) => string = id => id): string | null {
  const destination = nodeLabel(nodeId);
  const capability = fleet.remote_launch;
  if (isAutoManagedTarget(nodeId)) {
    if (fleet.managed_compute && !fleet.managed_compute.enabled) {
      return `${destination} is unavailable because managed cloud VMs are disabled. Choose an available machine; your draft is kept.`;
    }
    if (!capability || capability.typed !== true) return TYPED_LAUNCH_UNSUPPORTED;
    if (pick.backend === "grok" || pick.backend === "vibe") {
      return `${harnessName(pick.backend)} is not supported on managed cloud VMs (${destination}). Choose Claude Code, Codex, OpenCode, or Antigravity, or pick Core; your draft is kept.`;
    }
    const harnesses = Array.isArray(capability.harnesses) ? capability.harnesses : [];
    if (!harnesses.includes(pick.backend)) {
      const supported = harnesses.length ? `This backend currently runs ${harnesses.map(harnessName).join(", ")} on remote nodes.` : "This backend has not enabled any harness on remote nodes yet.";
      return `Remote launch for ${pick.backend} (${pick.model}) is not supported on ${destination}. ${supported} Your draft and selection are kept; no mission was submitted.`;
    }
    if (capability.proxy_url_configured === false && remoteHarnessNeedsProxy(capability, pick.backend)) {
      return `${destination} cannot reach this backend's model proxy. Your draft and selection are kept; no mission was submitted.`;
    }
    return null;
  }
  const node = fleet.nodes?.find(n => n.id === nodeId);
  const blocked = nativeLaunchWarning(node?.launch_block);
  if (blocked) return blocked;
  if (!fleet.enabled || !node || (node.cordoned && !isAdministrationNode(node)) || !["online","degraded"].includes(node.status)) return `${destination} is unavailable. Choose an available machine; your draft is kept.`;
  if (node.quarantined_harnesses?.includes(pick.backend)) {
    return `${harnessName(pick.backend)} is temporarily unavailable on ${destination} after a provider region or egress rejection. Choose Core or another machine; your draft is kept.`;
  }
  if (!capability || capability.typed !== true) return TYPED_LAUNCH_UNSUPPORTED;
  const harnesses = Array.isArray(capability.harnesses) ? capability.harnesses : [];
  if (!harnesses.includes(pick.backend)) {
    const supported = harnesses.length ? `This backend currently runs ${harnesses.map(harnessName).join(", ")} on remote nodes.` : "This backend has not enabled any harness on remote nodes yet.";
    return `Remote launch for ${pick.backend} (${pick.model}) is not supported on ${nodeId}. ${supported} Your draft and selection are kept; no mission was submitted.`;
  }
  if (capability.proxy_url_configured === false && remoteHarnessNeedsProxy(capability, pick.backend)) {
    return `${destination} cannot reach this backend's model proxy. Your draft and selection are kept; no mission was submitted.`;
  }
  return null;
}

export function remoteGoalPreflight(fleet: RemoteNodesResponse, nodeId: string, backend: string): string | null {
  if (!isAutoManagedTarget(nodeId) && !fleet.nodes?.some(n => n.id === nodeId)) return "The selected remote node is unavailable. Your draft is kept.";
  return remoteGoalSupport(fleet.remote_launch, backend) ? null : REMOTE_GOAL_UNSUPPORTED;
}
/** Native Grok uses managed OAuth and does not need the model proxy. Claude Code and OpenCode do, unless the server lists `requires_proxy_harnesses`. */
export function remoteHarnessNeedsProxy(capability: RemoteLaunchCapability, backend: string): boolean {
  const listed = capability.requires_proxy_harnesses;
  if (Array.isArray(listed)) return listed.includes(backend);
  return REMOTE_PROXY_HARNESSES.has(backend);
}
/** The capability could not be read at all (network/server error): refuse rather than guess. */
export function remoteLaunchUnconfirmed(nodeId: string, error: unknown): string {
  const detail = error instanceof Error ? error.message : String(error);
  return `Could not confirm remote launch support on ${nodeLabel(nodeId)}: ${detail}. Your draft and selection are kept; no mission was submitted.`;
}
/**
 * A launch refusal the composer can act on, parsed from the core's structured
 * JSON error body. `create_mission` answers with `{"error": …}` plus the
 * relevant counters; anything it doesn't recognize stays a plain message.
 */
export type LaunchRefusal =
  | { kind: "project_cap"; active: number; cap: number; message: string }
  | { kind: "project_blocked"; status: string; message: string }
  | { kind: "other"; message: string };

/** Best-effort parse of a structured core error body. */
function errorBody(error: unknown): Record<string, unknown> | null {
  if (!(error instanceof ApiError)) return null;
  const text = error.detail.trim();
  if (!text.startsWith("{")) return null;
  try {
    const parsed = JSON.parse(text) as unknown;
    return parsed && typeof parsed === "object" ? (parsed as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

const numberOr = (value: unknown, fallback: number) => (typeof value === "number" && Number.isFinite(value) ? value : fallback);

/**
 * Classify a failed launch. `parallel_missions_cap` is raised by the *project's*
 * autonomy grant (`grant.parallel_missions` in `src/api/control/mission_create.rs`), which
 * counts that project's non-terminal missions — it is not the backend-global
 * `max_parallel_missions` setting, and raising the global one does not clear it.
 * The message says so, because the two are easy to confuse.
 */
/**
 * How long the checks before a launch (project, fleet capability, Codex
 * access, image staging) may take. Their GETs can wait in the transport queue
 * behind a degraded link before their own wire deadline starts, so without
 * this a create could stay "starting" with no end. The create POST itself is
 * p0 and bounded by `REQUEST_TIMEOUT_MS`.
 */
export const LAUNCH_CHECK_TIMEOUT_MS = 45_000;
export const LAUNCH_TIMEOUT_MESSAGE = "Core didn’t confirm the launch in time. Retry is safe: the same launch can’t start twice. Your draft is kept.";

/** `work`, or a `RequestTimeoutError` once `ms` has passed. */
export function launchDeadline<T>(work: Promise<T>, ms = LAUNCH_CHECK_TIMEOUT_MS): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new RequestTimeoutError()), ms); });
  return Promise.race([work, deadline]).finally(() => clearTimeout(timer));
}

export function launchRefusal(error: unknown, project?: string | null): LaunchRefusal {
  // No answer in time: the retry reuses the idempotency key, so it cannot make a second mission.
  if ((error as { name?: unknown } | null)?.name === "TimeoutError") return { kind: "other", message: LAUNCH_TIMEOUT_MESSAGE };
  const body = errorBody(error);
  const code = typeof body?.error === "string" ? body.error : null;
  const where = project ? `"${project}"` : "this project";
  if (code === "parallel_missions_cap") {
    const active = numberOr(body?.active, 0);
    const cap = numberOr(body?.cap, 0);
    return {
      kind: "project_cap",
      active,
      cap,
      message:
        `${where} has reached its limit of ${cap} unfinished agents (${active} in use). ` +
        `Finish an agent or increase the limit in Project settings. Your draft is kept.`,
    };
  }
  if (code === "project_paused" || code === "project_archived" || code === "project_blocked") {
    const status = code.replace("project_", "");
    return {
      kind: "project_blocked",
      status,
      message: `${where} is ${status}, so no new agents can start in it. Resume the project first. Your draft is kept.`,
    };
  }
  if (code === "campaign_exists") {
    return { kind: "other", message: `${where} already has a campaign agent running. Finish it before starting another. Your draft is kept.` };
  }
  // Core explains a refusal it expects to clear by itself (`retry_after_secs`) in its own words.
  if (typeof body?.message === "string" && body.message.trim() && typeof body.retry_after_secs === "number") {
    return { kind: "other", message: `${body.message.trim()} Your draft is kept.` };
  }
  return { kind: "other", message: launchError(error) };
}

export function isLocalBusyRefusal(error: unknown): boolean {
  if (!(error instanceof ApiError)) return false;
  const body = errorBody(error);
  const code = typeof body?.error === "string" ? body.error : null;
  return code === "local_run_busy" || code === "local_launcher_unavailable";
}

export function launchError(error: unknown): string {
  if (error instanceof ApiError && /remote_command.*required/i.test(error.detail)) return TYPED_LAUNCH_UNSUPPORTED;
  if (error instanceof ApiError) {
    const body = errorBody(error);
    const code = typeof body?.error === "string" ? body.error : null;
    if (code === "local_run_busy") {
      return "This mission is still running a turn and couldn’t queue your message yet. Wait for it to finish and send again — your draft is back in the composer.";
    }
    if (code === "local_launcher_unavailable") {
      return "The local mission launcher is unavailable right now. Your draft is back in the composer.";
    }
    return error.detail || "The launch request was rejected. Your draft is kept.";
  }
  return error instanceof Error ? error.message : String(error);
}
/**
 * Phases that need no banner: the mission is healthy and in flight, and the
 * only thing a line of text would add is a claim the user can already see.
 * Where it is running is in the mission footer; that it is running is carried
 * by the pending animation on their own prompt.
 *
 * Everything else stays: anything waiting on the user, anything the server is
 * unsure about, and every failure.
 */
const QUIET_PHASES = new Set(["Starting", "Running", "Resuming"]);

export function isRecoveryScheduled(mission: Mission | null | undefined): boolean {
  return mission?.status === "interrupted" && mission.terminal_reason === "usage_limit_wait" && !!mission.recovery;
}

export function missionPhase(mission: Mission | null, activity: boolean): {label: string; moving: boolean; detail: string; failed?: boolean} {
  const status = mission?.status;
  if (!status) return { label: "Loading mission", moving: true, detail: "Checking the accepted mission status." };
  const recovery = mission?.recovery;
  if (isRecoveryScheduled(mission) && recovery) {
    const at = new Date(recovery.resume_at);
    const time = Number.isFinite(at.getTime()) ? at.toLocaleTimeString([], {hour:"2-digit",minute:"2-digit"}) : "the scheduled time";
    const cause = recovery.kind === "quota" ? "Waiting for the provider limit to reset."
      : recovery.kind === "output_limit" ? "The provider truncated its response. The agent will continue with shorter responses."
      : recovery.kind === "background" ? "The agent is checking its background tasks."
      : "The provider connection was interrupted.";
    return { label: "Recovery scheduled", moving: false, detail: `${cause} Resumes automatically at ${time} (attempt ${recovery.attempt}/${recovery.max_attempts}).` };
  }
  if (["failed","interrupted","cancelled","canceled","not_feasible","blocked"].includes(status)) {
    const reason = mission?.terminal_reason ?? mission?.remote_job?.terminal_reason ?? mission?.execution?.terminal_reason;
    const classified: Record<string, {label: string; detail: string}> = {
      provider_budget_exhausted: {label: "Budget exhausted", detail: "Review the spending limit before resuming."},
      codex_exit_101: {label: "Interrupted", detail: "Codex stopped unexpectedly. Review the last actions before resuming."},
      remote_grok_auth_required: {label: "Reconnect required", detail: "Reconnect the provider account or repair the node's Core credentials, then resume."},
      remote_auth_required: {label: "Reconnect required", detail: "Reconnect the provider account or repair the node's Core credentials, then resume."},
      remote_provider_policy: {label: "Blocked by provider", detail: "The provider blocked this response. Review the request before resuming."},
      remote_configuration: {label: "Setup required", detail: "Check the node's CLI, selected model, and workspace before resuming."},
      remote_transport_error: {label: "Connection failed", detail: "Automatic recovery could not continue. Check the connection, then resume."},
      remote_quota: {label: "Usage limit reached", detail: "The provider limit was reached. Check its reset time before resuming."},
    };
    if (reason && classified[reason]) return {...classified[reason], moving: false, failed: true};
    if (status === "blocked") return {label:"Waiting for input",moving:false,detail:"The mission is not currently running."};
    return { label: status === "interrupted" ? "Interrupted" : status.startsWith("cancel") ? "Cancelled" : "Failed", moving: false, failed: true,
      detail: status === "interrupted" && ["service_restart", "server_shutdown"].includes(reason ?? "")
        ? isClientPlacement(mission)
          ? "The backend restarted and marked this conversation interrupted. This does not confirm that the agent on your computer stopped."
          : "The backend restarted during this run. The conversation is preserved; send a follow-up to continue if it does not resume."
        : reason === "stalled" || reason === "watchdog_stalled" ? "Core stopped this execution after no progress was detected. Resume to inspect existing work and continue."
        : reason === "cancelled" ? "The execution was interrupted before completion. Resume to continue from the saved conversation."
        : reason === "orphan_no_runner" ? "The backend could not find an active runner."
        : ["operator_cancelled_detached_run", "remote_job_cancelled"].includes(reason ?? "") ? "The run was stopped. Send a follow-up or click Resume to continue."
        : mission?.status_message ?? reason?.replaceAll("_", " ") ?? "The mission stopped before completion." };
  }
  const run = missionActivity(mission);
  if (mission && (run.reason === "awaiting_wakeup" || run.reason === "background")) {
    if (run.reason === "awaiting_wakeup" && mission.continuation && run.label) {
      const wake = missionPresentation(mission);
      if (wake.tone === "attention") return { label: wake.label, moving: false, detail: "Open the wake-up to review delivery." };
      if (mission.continuation.items.some(isQuotaWait)) {
        const quota = (mission.terminal_reason ?? mission.execution?.terminal_reason) === "antigravity_quota_wait";
        return { label: quota ? "Retry scheduled" : "Wake-up scheduled", moving: false, detail: run.label };
      }
    }
    const children = mission.live_children_count ?? 0;
    const hasWakeup =
      mission.status === "awaiting_wakeup" ||
      (mission.continuation?.count ?? 0) > 0 ||
      Boolean(mission.continuation?.items.length) ||
      (mission.terminal_reason ?? mission.execution?.terminal_reason) === "awaiting_wakeup";
    const detail = run.reason === "background"
      ? children > 0 && hasWakeup
        ? "Waiting on active child agents between turns; will resume automatically when its scheduled wake-up fires."
        : children > 0
          ? "Waiting on active child agents between turns."
          : "Background work is running between turns."
      : "Paused between turns; will resume automatically when its scheduled wake-up is delivered.";
    return {
      label: missionPresentation(mission).label,
      moving: false,
      detail,
    };
  }
  if (["completed","done"].includes(status)) return { label:"Completed", moving:false, detail:activity ? "" : "The mission completed without transcript output." };
  if (["awaiting_user","waiting_user","acknowledged"].includes(status)) return {label:"Ready for a follow-up",moving:false,detail:activity ? "" : "Send a message to continue this conversation."};
  if (["paused","blocked"].includes(status)) return {label:status==="paused"?"Paused":"Waiting for input",moving:false,detail:"The mission is not currently running."};
  const job = mission?.remote_job;
  if (job || mission?.execution?.state === "waiting_remote_job") {
    if (job?.phase === "reconnecting" || job?.node_state === "reconnecting") return {label:"Reconnecting",moving:true,detail:"The node is temporarily unreachable. The existing job is preserved; no replacement will start until its outcome is known."};
    // Active means durable acceptance, not that the selected harness is running.
    if (remoteJobFailed(job)) {
      const detail = job?.error
        ?? (hasFailureTerminalReason(job?.terminal_reason) ? job!.terminal_reason!.replaceAll("_", " ") : undefined)
        ?? `Remote job ${job?.node_state ?? "exited"}${job?.exit_code != null ? ` (exit ${job.exit_code})` : ""}.`;
      return { label: "Remote job stopped", moving: false, failed: true, detail };
    }
    if (job?.phase === "finished" || job?.finished_at) return {label:"Remote job finished",moving:false,detail:"Waiting for the backend to finalize the mission."};
    if (job?.phase === "submit_ambiguous") return {label:"Checking submission",moving:true,detail:"The backend is checking whether the remote node accepted the job."};
    if (job?.phase === "unobserved" || job?.phase === "lease_only") return {label:"Checking remote job",moving:true,detail:"Waiting for a current remote job status. Execution is not confirmed."};
    if (job?.node_state === "running") return {label:"Running",moving:true,detail:"The remote node reports the job is running."};
    if (job?.node_state === "queued") return {label:"Queued",moving:true,detail:"The remote node is waiting for a runner slot."};
    return {label:"Remote job accepted",moving:true,detail:"Waiting for the remote node to confirm execution."};
  }
  if (status === "resuming") return {label:"Resuming",moving:true,detail:"Waiting for the runner to resume."};
  const slotWait = queueWaitLabel(mission);
  if (slotWait) return {label:slotWait,moving:true,detail:"Every parallel slot on Core is busy. This mission starts automatically when one frees up."};
  if (isQueued(status)) return {label:"Queued",moving:true,detail:"Request accepted. Waiting for the runner to start."};
  if (["active","running","starting"].includes(status)) return {label:activity?"Running":"Starting",moving:true,detail:activity?"":"Request accepted. Waiting for the first output."};
  return {label:status.replaceAll("_"," "),moving:false,detail:""};
}
/** Goal mode from persisted state first, then from the accepted prompt (covers the optimistic window before the server answers). */
export function missionGoal(mission: Mission | null | undefined, receipt?: LaunchReceipt): string | null {
  if (mission?.goal_mode && mission.goal_objective) return mission.goal_objective;
  return goalObjective(receipt?.prompt) ?? goalObjective(mission?.history?.find(entry => entry.role === "user")?.content);
}
/**
 * A phase not worth a banner: either healthy and in flight, or settled with
 * nothing left to explain. A finished mission whose answer is right there needs
 * no "Completed" line above it — but one that finished with no output keeps its
 * banner, because that line is the only explanation of an empty transcript.
 */
export function phaseIsQuiet(phase: { label: string; failed?: boolean; moving?: boolean; detail?: string }): boolean {
  if (phase.failed) return false;
  if (QUIET_PHASES.has(phase.label)) return true;
  return !phase.moving && !phase.detail;
}

/**
 * The status above a transcript. Renders nothing at all while a mission is
 * simply working — no text, no reserved space — so the prompt and the answer
 * sit together. The state is still announced: `MissionPending` carries it to
 * assistive technology, and anything actionable or failed still draws a
 * compact banner here.
 */
export function LaunchStatus(p: { destination: string; mission?: Mission | null; activity?: boolean; transcriptPending?: boolean; submitting?: boolean; goal?: string | null; failureInTranscript?: boolean; onResume?: () => void; onCancelRecovery?: () => void; onResetRedeemed?: () => void; recoveryPending?: boolean; onForceSlot?: () => void; forceSlotPending?: boolean }) {
  const phase = () => p.submitting ? {label:"Starting",moving:true,detail:"Submitting your request…",failed:false} : missionPhase(p.mission ?? null, !!p.activity);
  return <Show when={!(p.transcriptPending && phase().label === "Completed") && !phase().failed && !(phase().label === "Queued" && !p.mission?.remote_job && !p.mission?.remote_node_id) && (!phaseIsQuiet(phase()) || (!p.activity && !p.submitting && phase().label === "Starting")) && !(p.activity && phase().label === "Remote job accepted")}>
    <div class={`launch-status ${phase().failed ? "failed" : ""}`} role="status" aria-live="polite">
      <div><Show when={phase().moving}><span class="launch-pulse" aria-hidden="true" /></Show><Show when={p.goal}><GoalTag class="small" /></Show><span>{phase().label} on {p.destination}</span><Show when={p.onForceSlot && canForceSlot(p.mission)}><button type="button" class="force-slot-btn" disabled={p.forceSlotPending} title="Bypass the worker slot queue using the 1-extra operator slot" onClick={() => p.onForceSlot?.()}>{p.forceSlotPending ? "Starting…" : "Run now"}</button></Show></div>
      <Show when={phase().detail}><p>{phase().detail}</p></Show>
      <Show when={phase().label === "Recovery scheduled"}><div class="recovery-actions">
        <Show when={p.mission && p.mission.recovery?.kind === "quota"}>
          <Suspense><LazyQuotaResetAction mission={p.mission!} disabled={p.recoveryPending} onResetRedeemed={p.onResetRedeemed} /></Suspense>
        </Show>
        <Show when={p.onResume}><button type="button" tabIndex={0} disabled={p.recoveryPending} onClick={() => p.onResume?.()}>Resume now</button></Show>
        <Show when={p.onCancelRecovery}><button type="button" tabIndex={0} disabled={p.recoveryPending} onClick={() => p.onCancelRecovery?.()}>Cancel recovery</button></Show>
      </div></Show>
    </div>
  </Show>;
}

/** Failures belong after the prompt/output, using the shared red notice. */
export function MissionFailure(p: { recoveryActions?: (text: string) => JSX.Element; mission?: Mission | null; error?: string; active?: boolean; failureInTranscript?: boolean; localLogin?: boolean; onResume?: () => void; onOpenSource?: () => void }) {
  const phase = () => missionPhase(p.mission ?? null, false);
  const message = () => p.error || (phase().detail === "client runner"
    ? "The local run could not be completed. Retry on the computer that started it."
    : phase().detail || "The mission stopped before completion.");
  const resumable = () => !!p.onResume && phase().label !== "Cancelled" && !isNonResumableError(message(), p.mission?.backend);
  const localVerify = () => !!p.localLogin && p.mission?.backend === "antigravity" && isAntigravityVerificationText(message());
  return <Show when={!p.active && !p.failureInTranscript && (p.error || phase().failed)}><ErrorNotice backend={p.mission?.backend} title={phase().failed && !["Failed", "Interrupted", "Cancelled"].includes(phase().label) ? phase().label : phase().label === "Cancelled" ? "Mission cancelled" : phase().label === "Interrupted" && !p.error ? "Mission interrupted" : "Mission failed"} error={message()}>
    {p.recoveryActions?.(message())}
    <Show when={localVerify()}>
      <div class="error-notice-meta">Account: <code>Local login</code></div>
      <button type="button" class="error-notice-link primary" title="Open Google's verification in your browser" onClick={() => void openExternalUrl(LOCAL_ANTIGRAVITY_VERIFY_URL)}>Verify with Google</button>
    </Show>
    <Show when={resumable()}><button type="button" class={localVerify() ? "error-notice-link" : "error-notice-link primary"} title="Continue from where the work stopped" onClick={() => p.onResume?.()}>{localVerify() ? "Retry" : "Resume"}</button></Show>
    <Show when={p.onOpenSource}><button type="button" class="error-notice-link" onClick={() => p.onOpenSource?.()}>Open original conversation</button></Show>
  </ErrorNotice></Show>;
}

/** Visible, compact feedback while the first meaningful output is pending. */
export function MissionPending(p: { destination: string; label: string; onForceSlot?: () => void; forceSlotPending?: boolean }) {
  return <div class="agent-wait-status" role="status" aria-live="polite"><span class="launch-pulse" aria-hidden="true" /><span>{p.label} on {p.destination}…</span><Show when={p.onForceSlot}><button type="button" class="force-slot-btn" disabled={p.forceSlotPending} title="Bypass the worker slot queue using the 1-extra operator slot" onClick={() => p.onForceSlot?.()}>{p.forceSlotPending ? "Starting…" : "Run now"}</button></Show></div>;
}
