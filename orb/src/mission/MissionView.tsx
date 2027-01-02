import { missionAssignedNode, missionNode, nodeLabel } from "../machines/nodes";
import { seedDelivered } from "../localFolder";
import { statusSummary, canForceSlot, executionPhaseLabel, pendingTurnAllowed, isArchived, isFailedStatus, isLive, isReopenable, isRunning, isSettingsIdle, isWorking, remoteJobEnded } from "../missionStatus";
import { errorText, log, swallow } from "../log";
import { flushClientLink } from "../clientLink";
import {CodexSpeedPicker, missionSpeed} from '../CodexSpeedPicker';
import { LocalAccountPicker } from "../ClaudePermissionPicker";
import { setLocalAccountSource, type LocalAccountSource } from "../localAccounts";
import { ConfirmDialog } from "../Dialog";
import { Picker } from "../Picker";
import { Popover } from "../Popover";
import { RemoteQueue, type RemoteQueueHandle } from "../RemoteQueue";
import { MissionCyber } from "../cyberAccess";
import { GOAL_HARNESSES, REMOTE_GOAL_UNSUPPORTED, remoteGoalSupport } from "../goal";
import { applyRemoteGoalEvent, remoteGoalPhase, remoteGoalStatusLabel, type RemoteGoalProjection } from "../remoteGoal";
import {NextReminder} from "../AutomaticReminder";
import { LazyCloudConversation, peekCloudAgentsModule } from "../cloudAgentsLoader";
import {QueuedMessages} from "../QueuedMessages";
import {type LocalQueueEdit,enqueueLocalMessage,queuedLocalMessages,acceptedLocalMessages,forgetAcceptedLocalMessages,sendQueuedNow,resumePrompt} from "../localMessageQueue";
import {createQueuedEdit} from "../queuedEdit";
import {messagePresentation} from "../messagePresentation";
import {createPlanProgress, type PlanProgressData} from "../PlanProgress";
const SideQuestions = lazy(() => import("../SideQuestionPanel").then(module => ({ default: module.SideQuestions })));
import type { SideQuestionsHandle } from "../SideQuestionPanel";
import { consumeSideQuestionOpenHint, peekSavedSideQuestion, peekSideQuestionOpen, readSideQuestion, rememberSideQuestionOpen, sideQuestionKey } from "../sideQuestionStorage";
import { useSidePanel } from "../FilePanel";
import { AgentActivity, activityShouldCollapse } from "../AgentActivity";
import { localRunKnown } from "../localAgents";
const ChangeMachine = lazy(() => import("../ChangeMachine").then(module => ({ default: module.ChangeMachine })));
const preloadMachineDestinations = (id: string) => { void import("../ChangeMachine").then(m => m.preloadMachineDestinations(id)); };
const NativeInteraction = lazy(() => import("../NativeInteraction").then(m => ({ default: m.NativeInteraction })));
import { imagePrompt, stageRemoteImages, type DraftImage } from "../imageAttachments";
import { isDaybreakHardwareKeyError, isGooglePlanSignInFailure } from "../ErrorNotice";
const GooglePlanRecovery = lazy(() => import("../GooglePlanRecovery").then(m => ({ default: m.GooglePlanRecovery })));
const DaybreakHardwareKeyRecovery = lazy(() => import("../DaybreakHardwareKeyRecovery").then(m => ({ default: m.DaybreakHardwareKeyRecovery })));
import { RequestTimeoutError } from "../api";
import { ErrorToast, hasToast } from "../toast";
import { MissionFailure, LaunchStatus, MissionPending, missionPhase, rememberLaunch, recalledLaunch, missionDestination, withInitialPrompt, launchError, isLocalBusyRefusal, missionGoal, dockModelLabel, type LaunchReceipt } from "../missionLaunch";
import { chipToAttachment, loadAttachItems, mentionedChips, type AttachChip } from "../attach";
import { shallowEqual } from "../poll";
import { Show, Suspense, batch, createMemo, createSignal, createEffect, lazy, on, onCleanup, onMount, untrack } from "solid-js";
import { Portal } from "solid-js/web";
import * as Ic from "../icons";
import { transferAccess } from "../transferAccess";
const ForkMission = lazy(() => import("../ForkMission").then(module => ({ default: module.ForkMission })));
import { forkSource, latestVersionId, versionLabel } from "../missionTree";
import { lookupMissionById } from "../missionLookup";
import { heldAfterHistory, livePresentationSocket, type StreamEvent } from "../stream";
import { queuedUserEvents } from "../transcriptLattice";
import { localActivitiesToStreamItems } from "../workModel";
const Chapters = lazy(() => import("../Chapters").then(module => ({ default: module.Chapters })));
const TurnRecap = lazy(() => import("../TurnRecap").then(module => ({ default: module.TurnRecap })));
import { Transcript, UserTurn, applyStreamEvent, applyStreamEvents, type StreamItem } from "../Transcript";
import { cacheRemember } from "../pageCache";
import { antigravityBaseModel, defaultEffortLabel, effortDisplayParts, effortLabel, normalizeEffort, supportedEfforts } from "../effort";
import {
  applyLiveEventsToTranscriptCache,
  applyWarmMissionPatch,
  attachMissionStream,
  clearWarmMissionSettingsPatch,
  extractMissionSettingsPatch,
  hasFreshNetworkTranscript,
  missingReplyCursor,
  isMissionDirtyWhileUnfocused,
  isMissionWarmLive,
  isTranscriptBehindMission,
  pendingMissionDetailRefresh,
  abandonTranscriptRead,
  loadOlderTranscript,
  loadFullToolCall,
  loadTranscript,
  peekReadyTranscript,
  peekTranscript,
  peekTranscriptHeight,
  prepareTranscriptSearch,
  putTranscript,
  putTranscriptHeight,
  putTranscriptItems,
  refreshTranscript,
  retainTranscript,
  livePresentationActivity,
  transcriptVersion,
} from "../missionCache";
import { ConversationSkeleton, DelayedTranscriptSkeleton, ActivitySkeleton } from "../Skeleton";
import { missingQuestionList, hasOpenTranscriptItems, hasSettledTurnReply, settleTranscriptForStoppedMission, stripGoalCompletionMarkers, visibleTranscript, removeUsers, mapUsers, reuseUnchanged } from "../transcriptModel";
import { isTerminalOrStoppedStatus, parseMetadataUpdatedAt } from "../clientProjectionMerge";
import { isFleetNodeOnline } from "../machineLoad";
import { pollWhileVisible } from "../poll";
import { contextPct, contextWindow, estimateTokens, formatTokens } from "../missionContext";
import {
  localBinding,
  rememberBinding,
  localLiveText,
  localActivities,
  localFailure,
  recordLocalFailure,
  localRunActive,
  reconcileLocalRun,
  refreshLocalAgents,
  stopLocal,
  listMissionCheckpoints,
  restoreMissionCheckpoint,
  type CheckpointMeta,
  type LocalBinding,
} from "../localAgents";
import { timed } from "../diagnostics";
import {
  getMission,
  isClientPlacement,
  isConnected,
  isMissionParticipant,
  modelPickerItems,
  shortModelLabel,
  cancelMission,
  forceMissionSlot,
  setClientMissionStatus,
  sendMissionMessage,
  resumeRemoteGoal,
  isTransientNetworkError,
  connectionVersion,
  updateMissionSettings,
  type Mission,
  type RemoteLaunchCapability,
} from "../api";

import { harnessChoices, refreshHarnessChoices, refreshDestinationCatalog } from "../harnessPick";
import { Composer, floatingDock } from "../composer/Composer";
import { createPinnedScroll } from "./pinnedScroll";
import { JumpToLatest } from "./JumpToLatest";
import { deliverInOrder } from "./sendQueue";
import { missionActivity, statusEventPatch, beginHandoff, endHandoff, missionHandoff } from "../missionStatus";
import { createHandoffTracker } from "./handoff";
import { copyText } from "../clipboard";
import { type RemoteSend, observeQueueSettlement, prepareQueueTransfer, retireQueueTransferBySource, remoteSendScope, reserveRemoteSend, retireRemoteSend, recoverRemoteSends } from "./remoteSendJournal";
import { createOptimisticList, overlapsDeliveredTurn, activeDeliveredText } from "./optimisticList";
import { statusAdmission, statusVersion, followupAfterTerminal, snapshotAdmitted, withOwnedExecution } from "../missionSnapshot";
import {
  stepFollowupEnqueueOptimistic,
  stepFollowupPollReconcile,
} from "../followupQueueState";
import { notify } from "../toast";
import { usageTelemetry } from "../usageTelemetry";
import { networkHealth, networkHealthSnapshot } from "../networkHealth";
import { fulfillSearchTarget, hasPendingSearchTarget, pendingSearchTarget } from "../searchTarget";

const inflightSettings = new Map<string, Promise<unknown>>();
function trackMissionSettings<T>(missionId: string, request: Promise<T>): Promise<T> {
  clearWarmMissionSettingsPatch(missionId);
  const prev = inflightSettings.get(missionId) ?? Promise.resolve();
  const chained = prev.catch(() => undefined).then(() => request);
  const tracked = chained.then(() => undefined, () => undefined).finally(() => {
    if (inflightSettings.get(missionId) === tracked) inflightSettings.delete(missionId);
  });
  inflightSettings.set(missionId, tracked);
  return chained;
}
export function mergeIncomingMission(prev: Mission | null, incoming: Mission): Mission {
  if (!prev || prev.id !== incoming.id) return incoming;
  const history = incoming.history?.length ? incoming.history : prev.history;
  const curTs = parseMetadataUpdatedAt(prev.metadata_updated_at), incTs = parseMetadataUpdatedAt(incoming.metadata_updated_at);
  const keepTitle = typeof incoming.title !== "string" || (curTs !== null && (incTs === null || incTs < curTs));
  const title = keepTitle ? prev.title : incoming.title;
  const metadata_updated_at = keepTitle ? prev.metadata_updated_at : (incoming.metadata_updated_at ?? prev.metadata_updated_at);
  const titlePatch = { title, ...(metadata_updated_at !== undefined ? { metadata_updated_at } : {}) };
  if (!snapshotAdmitted(prev, incoming)) {
    return prev.history === history && prev.title === title && prev.metadata_updated_at === metadata_updated_at ? prev : { ...prev, history, ...titlePatch };
  }
  incoming = withOwnedExecution(incoming);
  const reconciledSyncFlags: Pick<Mission, "local_sync_pending" | "local_sync_local_only" | "local_sync_error"> = {
    local_sync_pending: incoming.local_sync_pending ?? false,
    local_sync_local_only: incoming.local_sync_local_only ?? false,
    local_sync_error: incoming.local_sync_error ?? null,
  };
  const staleActiveEndedJob =
    !isLive(prev.status) &&
    isLive(incoming.status) &&
    !!incoming.remote_job &&
    remoteJobEnded(incoming.remote_job) &&
    (!prev.remote_job?.job_id || prev.remote_job.job_id === incoming.remote_job.job_id);
  const merged = staleActiveEndedJob
    ? {
        ...prev,
        ...incoming,
        ...titlePatch,
        ...reconciledSyncFlags,
        history,
        status: prev.status,
        terminal_reason: prev.terminal_reason ?? incoming.terminal_reason,
        status_message: prev.status_message ?? incoming.status_message,
      }
    : { ...prev, ...incoming, ...titlePatch, ...reconciledSyncFlags, history };
  if (!inflightSettings.has(incoming.id)) return merged;
  return {
    ...merged,
    backend: prev.backend,
    agent: prev.agent,
    model_override: prev.model_override,
    model_effort: prev.model_effort,
    fast_mode: prev.fast_mode,
    service_tier: prev.service_tier,
    config_profile: prev.config_profile,
  };
}

export function localHistoryToStreamEvents(
  missionId: string,
  history: Mission["history"],
  outstandingOutbox: ReadonlyArray<{ id: string; text: string }> = [],
): StreamEvent[] {
  const claimedIds = new Set<string>();
  return history
    .filter(row => row.content)
    .map((row, index) => {
      let id = typeof row.id === "string" && row.id ? row.id : "";
      if (!id && row.role === "user") {
        const clean = row.content.trim();
        const match = outstandingOutbox.find(entry => !claimedIds.has(entry.id) && entry.text.trim() === clean);
        if (match) id = match.id;
      }
      if (id) claimedIds.add(id);
      return {
        type: row.role === "user" ? "user_message" : "assistant_message",
        data: { id: id || `local:${missionId}:${index}`, content: row.content },
      };
    });
}

/**
 * The one merge of a client mission's local-origin history (orb-locald's
 * per-turn record: complete, but without tool rows or hidden prompts) with
 * Core's event stream (in sequence order, but possibly windowed or missing
 * rows the local run has not synced yet). Returns null when Core already shows
 * everything the local history holds. See docs/client-placement-device.md.
 *
 * Both lists are in the order things happened, and the merge keeps both
 * orders: each local row is aligned to the next Core row with the same
 * identity (its message id; for a row without one, the same role and text,
 * never past a Core row carrying another local row's id) and the Core row is
 * shown in its place. Rows only one side holds stay between the same aligned
 * neighbours, and a message id is shown once.
 */
export function reconcileLocalOriginEvents(
  missionId: string,
  remoteStream: ReadonlyArray<StreamEvent>,
  localHistory: Mission["history"] | undefined,
  outbox: ReadonlyArray<{ id: string; text: string }> = [],
): StreamEvent[] | null {
  if (!localHistory?.length) return null;
  const localEvents = localHistoryToStreamEvents(missionId, localHistory, outbox);
  const countReplies = (evs: ReadonlyArray<StreamEvent>) =>
    evs.filter(e => e.type === "assistant_message" && String(e.data?.content ?? "").trim()).length;
  const countTurns = (evs: ReadonlyArray<StreamEvent>) =>
    evs.filter(e => e.type === "user_message" || e.type === "assistant_message").length;
  const localReplies = countReplies(localEvents), remoteReplies = countReplies(remoteStream);
  if (localReplies < remoteReplies || (localReplies === remoteReplies && countTurns(localEvents) <= countTurns(remoteStream))) {
    return null;
  }
  const idOf = (ev: StreamEvent) => ev.eventId || (typeof ev.data?.id === "string" ? ev.data.id : "");
  const isMessage = (ev: StreamEvent) => ev.type === "user_message" || ev.type === "assistant_message";
  const text = (ev: StreamEvent) => String(ev.data?.content ?? "").trim();
  const synthetic = (id: string) => !id || id.startsWith(`local:${missionId}:`);
  const localIds = new Set(localEvents.map(idOf).filter(id => !synthetic(id)));
  // Align each local row to the next Core row with the same identity.
  const match: number[] = [];
  let cursor = 0;
  for (const ev of localEvents) {
    const id = idOf(ev);
    let found = -1;
    for (let j = cursor; j < remoteStream.length; j++) {
      const remote = remoteStream[j];
      if (!isMessage(remote)) continue;
      const rid = idOf(remote);
      if (!synthetic(id)) {
        if (rid === id && remote.type === ev.type) { found = j; break; }
        continue;
      }
      if (rid && localIds.has(rid)) break;
      if (remote.type === ev.type && text(remote) === text(ev)) { found = j; break; }
    }
    match.push(found);
    if (found >= 0) cursor = found + 1;
  }
  if (remoteStream.length && match.every(j => j < 0)) return null;
  const out: StreamEvent[] = [];
  const shown = new Set<string>();
  let changed = false;
  const push = (ev: StreamEvent, local: boolean) => {
    const id = isMessage(ev) ? idOf(ev) : "";
    if (id && shown.has(id)) { changed ||= !local; return; }
    if (id) shown.add(id);
    changed ||= local;
    out.push(ev);
  };
  let remoteAt = 0, localAt = 0;
  // Rows only one side holds, between two aligned rows. Core-only rows belong
  // to the turn of the gap's last local user message.
  const flushGap = (remoteEnd: number, localEnd: number) => {
    const gap = localEvents.slice(localAt, localEnd);
    let lastUser = -1;
    gap.forEach((ev, i) => { if (ev.type === "user_message") lastUser = i; });
    for (const ev of gap.slice(0, lastUser + 1)) push(ev, true);
    for (const ev of remoteStream.slice(remoteAt, remoteEnd)) push(ev, false);
    for (const ev of gap.slice(lastUser + 1)) push(ev, true);
  };
  match.forEach((j, i) => {
    if (j < 0) return;
    flushGap(j, i);
    push(remoteStream[j], false);
    remoteAt = j + 1;
    localAt = i + 1;
  });
  flushGap(remoteStream.length, localEvents.length);
  return changed ? out : null;
}

type RecoveryPickers = {
  changeModel: () => void;
  canChangeModel: () => boolean;
  canSwitch: (backend: string) => boolean;
  switchTo: (backend: string) => void;
};
export function MissionDock(p: {
  bindRecovery?: (actions: RecoveryPickers) => void;
  mission: Mission | null;
  active?: boolean;
  items: StreamItem[];
  usedTokens?: number;
  tokenLimit?: number;
  destination: string;
  syncing?: boolean;
  onMission?: (mission: Mission, authoritative?: boolean) => void;
  onError?: (message: string) => void;
  onClearError?: () => void;
  onFork?: (mission: Mission) => void;
}) {
  const [machineOpen, setMachineOpen] = createSignal(false);
  // A restored tab can still point at an earlier version. Keep its transcript
  // and controls together and offer the confirmed destination explicitly.
  const newerVersion = createMemo(() => {
    const source = p.mission;
    if (!source || isWorking(source.status)) return;
    const lookup = (id: string) => id === source.id ? source : lookupMissionById(id);
    const latest = latestVersionId(source.id, lookup);
    if (latest !== source.id) return lookup(latest);
  });
  const failedPreview = () => {
    const source = p.mission;
    if (!source || source.superseded_by_mission_id || isWorking(source.status)) return;
    const transfer = transferAccess()?.transferForSource(source.id);
    if (transfer?.stage === "failed") return transfer.destination;
  };
  const [forkOpen, setForkOpen] = createSignal(false);
  const [transferTarget, setTransferTarget] = createSignal<string>();
  const used = createMemo(() => p.usedTokens ?? estimateTokens(p.items));
  const windowSize = () => p.tokenLimit ?? contextWindow(p.mission?.backend);
  const pct = () => contextPct(used(), windowSize());
  const [open, setOpen] = createSignal(false);
  const [modelOpen, setModelOpen] = createSignal(false);
  const [effortOpen, setEffortOpen] = createSignal(false);
  const [saving, setSaving] = createSignal(false);
  const delayed = (on: () => boolean, ms: number) => {
    const [v, setV] = createSignal(false);
    createEffect(() => {
      if (!on()) { setV(false); return; }
      const t = setTimeout(() => setV(true), ms);
      onCleanup(() => clearTimeout(t));
    });
    return v;
  };
  const showReconnecting = delayed(() => networkHealth() === "reconnecting", 650);
  const syncActive = () => Boolean(p.mission?.local_sync_pending && !p.mission?.local_sync_error && isConnected() && !p.mission?.local_sync_local_only && networkHealth() !== "reconnecting");
  const syncDelayed = delayed(syncActive, 2500);
  const dockPill = (): [string, string, string] | null => {
    const nh = networkHealth();
    if (isConnected() && ((nh === "reconnecting" && showReconnecting()) || (nh === "slow" && (p.syncing || isWorking(p.mission?.status))))) {
      return nh === "reconnecting"
        ? [nh, "Reconnecting", "Reconnecting live sync"]
        : [nh, "Slow link", `Slow link (${networkHealthSnapshot().srttMs} ms)`];
    }
    const m = p.mission;
    if (!m?.local_sync_pending || m.local_sync_error) return null;
    return syncActive()
      ? (syncDelayed() ? ["local-sync is-syncing", "Syncing…", "Syncing to Core…"] : null)
      : ["local-sync", "Local", "Saved locally"];
  };
  const binding = () => p.mission ? localBinding(p.mission.id) : undefined;
  const catalogMachine = () => binding() ? "local" : missionAssignedNode(p.mission) ?? "core";
  const choice = () => harnessChoices(catalogMachine(), binding()?.accountSource).find((c) => c.backend.id === p.mission?.backend);
  const harnessName = () => choice()?.backend.name ?? p.mission?.backend ?? "";
  const modelId = () => (p.mission?.backend === "antigravity" ? antigravityBaseModel(p.mission?.model_override) : p.mission?.model_override) || "";
  const modelLabel = createMemo(() => {
    const id = modelId();
    const m = choice()?.models.find((x) => x.value === id || (p.mission?.backend === "antigravity" && antigravityBaseModel(x.value) === id));
    if (m) return dockModelLabel(harnessName(), shortModelLabel(m.label));
    return id ? dockModelLabel(harnessName(), shortModelLabel(id)) : "Default";
  });
  // Memos: a running mission is replaced on each poll; unchanged labels must
  // not rewrite the dock's attributes.
  const idle = createMemo(() => isSettingsIdle(p.mission?.status));
  const participant = createMemo(() => isMissionParticipant(p.mission));
  const models = () => choice()?.models ?? [];
  const canChangeModel = () => !participant() && !!p.mission && (models().length > 1 || (models().length === 1 && models()[0].value !== modelId()));
  const toggleModelPicker = () => {
    const opening = !modelOpen();
    setModelOpen(opening);
    if (opening && isConnected()) void refreshHarnessChoices();
    if (opening) refreshDestinationCatalog(catalogMachine(), binding()?.accountSource);
  };
  p.bindRecovery?.({
    canChangeModel,
    changeModel: () => { if (!modelOpen()) toggleModelPicker(); },
    canSwitch: id => harnessChoices(catalogMachine()).some(c => c.backend.id === id && c.models.length > 0),
    switchTo: id => { setTransferTarget(id); setForkOpen(true); },
  });
  // The mission's own stored effort, normalized against its harness: a mission
  // created before an effort was offered simply has none.
  const effort = () => normalizeEffort(p.mission?.model_effort, p.mission?.backend);
  const efforts = () => supportedEfforts(p.mission?.backend);
  // Effort can change during a turn: a running Claude session applies it at
  // once, any other mission from its next turn.
  const canChangeEffort = () => !participant() && !!p.mission && efforts().length > 0;
  const pickModel = async (value: string) => {
    const m = p.mission;
    if (!m || value === modelId() || saving()) { setModelOpen(false); return; }
    const previousModel = m.model_override;
    const previousUpdatedAt = m.updated_at;
    const optimisticAt = new Date(Math.max(Date.now(), Date.parse(m.updated_at || "") + 1 || Date.now())).toISOString();
    setSaving(true);
    setModelOpen(false);
    p.onMission?.({ ...m, model_override: value || null, updated_at: optimisticAt });
    try {
      const updated = await trackMissionSettings(m.id, updateMissionSettings(m.id, { model_override: value }));
      const latest = p.mission && p.mission.id === m.id ? p.mission : m;
      p.onMission?.(
        {
          ...latest,
          backend: updated.backend ?? latest.backend,
          agent: updated.agent ?? latest.agent,
          model_override: updated.model_override ?? null,
          model_effort: updated.model_effort ?? latest.model_effort,
          fast_mode: updated.fast_mode ?? latest.fast_mode,
          service_tier: updated.service_tier ?? latest.service_tier,
          config_profile: updated.config_profile ?? latest.config_profile,
          session_id: updated.session_id ?? latest.session_id,
          updated_at: updated.updated_at ?? latest.updated_at,
        },
        true,
      );
    } catch (e) {
      const latest = p.mission && p.mission.id === m.id ? p.mission : m;
      const revertedAt = latest.updated_at === optimisticAt ? previousUpdatedAt : latest.updated_at;
      p.onMission?.({ ...latest, model_override: previousModel, updated_at: revertedAt }, true);
      p.onError?.(e instanceof Error && e.message.includes("409") ? "Stop the current turn before switching models." : launchError(e));
    } finally { setSaving(false); }
  };
  /** Next-turn effort. "" is the core's documented clear back to the backend
   * default (`normalize_string_patch` trims it to a null). */
  const pickEffort = async (value: string) => {
    const m = p.mission;
    if (!m || value === (effort() ?? "") || saving()) { setEffortOpen(false); return; }
    const previousEffort = m.model_effort;
    const previousUpdatedAt = m.updated_at;
    const optimisticAt = new Date(Math.max(Date.now(), Date.parse(m.updated_at || "") + 1 || Date.now())).toISOString();
    setSaving(true);
    setEffortOpen(false);
    p.onMission?.({ ...m, model_effort: value || null, updated_at: optimisticAt });
    try {
      const updated = await trackMissionSettings(m.id, updateMissionSettings(m.id, { model_effort: value }));
      const latest = p.mission && p.mission.id === m.id ? p.mission : m;
      p.onMission?.(
        {
          ...latest,
          backend: updated.backend ?? latest.backend,
          agent: updated.agent ?? latest.agent,
          model_override: updated.model_override ?? latest.model_override,
          model_effort: updated.model_effort ?? null,
          fast_mode: updated.fast_mode ?? latest.fast_mode,
          service_tier: updated.service_tier ?? latest.service_tier,
          config_profile: updated.config_profile ?? latest.config_profile,
          session_id: updated.session_id ?? latest.session_id,
          updated_at: updated.updated_at ?? latest.updated_at,
        },
        true,
      );
    } catch (e) {
      const latest = p.mission && p.mission.id === m.id ? p.mission : m;
      const revertedAt = latest.updated_at === optimisticAt ? previousUpdatedAt : latest.updated_at;
      p.onMission?.({ ...latest, model_effort: previousEffort, updated_at: revertedAt }, true);
      p.onError?.(e instanceof Error && e.message.includes("409") ? "Stop the current turn before switching effort." : launchError(e));
    } finally { setSaving(false); }
  };
  const pickAccountSource = async (source: LocalAccountSource) => {
    const m = p.mission;
    const cur = binding();
    if (!m || !cur || saving() || participant()) return;
    const currentSource: LocalAccountSource = cur.accountSource === "core" ? "core" : "local";
    if (source === currentSource) return;
    const nextBinding: LocalBinding = { ...cur };
    if (source === "core") {
      nextBinding.accountSource = "core";
    } else {
      delete nextBinding.accountSource;
      delete nextBinding.coreAccount;
    }
    // Core-account Antigravity turns execute inside a private per-mission HOME; switching
    // between Core accounts and Local login cannot resume the other home's CLI session ID.
    if (m.backend === "antigravity") {
      delete nextBinding.sessionId;
    }
    setLocalAccountSource(cur.harness, source);
    try {
      await rememberBinding(m.id, nextBinding);
      p.onClearError?.();
      refreshDestinationCatalog("local", source);
      const nextChoice = harnessChoices("local", source).find(c => c.backend.id === m.backend);
      if (
        nextChoice?.models.length &&
        !nextChoice.models.some(x => x.value === modelId() || (m.backend === "antigravity" && antigravityBaseModel(x.value) === modelId()))
      ) {
        const first = modelPickerItems(nextChoice.models, nextChoice.backend.id)[0]?.id ?? nextChoice.models[0]?.value;
        if (first) {
          await rememberBinding(m.id, { ...nextBinding, model: first });
          await pickModel(first);
        }
      }
    } catch (e) {
      p.onError?.(launchError(e));
    }
  };
  // Warm the machine list once the conversation is idle so the menu opens filled.
  // A memo, not a bare accessor: `on` re-runs whenever its source re-runs, and
  // `p.mission` is replaced by every refresh even when the id is unchanged.
  const missionId = createMemo(() => p.mission?.id);
  createEffect(on(missionId, id => {
    if (!id || participant()) return;
    refreshDestinationCatalog(catalogMachine(), binding()?.accountSource);
    const timer = setTimeout(() => preloadMachineDestinations(id), 1500);
    onCleanup(() => clearTimeout(timer));
  }));
  return (
    <div class="under">
      <div class="fork-anchor under-loc-anchor">
        <Show
          when={!participant()}
          fallback={
            <span class="under-loc">
              <Show when={p.destination !== "Core" && p.destination !== "This computer" && !isClientPlacement(p.mission)} fallback={<Ic.LaptopIcon size={13} />}><Ic.CloudIcon /></Show>
              <span class="under-label">{p.destination}</span>
            </span>
          }
        >
          <button class="under-loc fork-trigger" title="Change machine…" aria-label="Change machine" aria-haspopup="menu" aria-expanded={machineOpen()} disabled={!p.mission} onPointerEnter={() => p.mission && preloadMachineDestinations(p.mission.id)} onFocus={() => p.mission && preloadMachineDestinations(p.mission.id)} onClick={() => { setForkOpen(false); setMachineOpen(!machineOpen()); }}>
            <Show when={p.destination !== "Core" && p.destination !== "This computer" && !isClientPlacement(p.mission)} fallback={<Ic.LaptopIcon size={13} />}><Ic.CloudIcon /></Show>
            <span class="under-label">{p.destination}</span> <Ic.ChevronDown size={10} />
          </button>
          <Show when={machineOpen() && p.mission}>{m => <ChangeMachine mission={m()} choices={harnessChoices()} choicesFor={machine => harnessChoices(machine.kind === "client" ? "local" : machine.kind === "node" ? machine.id : "core")} onDestination={machine => refreshDestinationCatalog(machine.kind === "client" ? "local" : machine.kind === "node" ? machine.id : "core")} onClose={() => setMachineOpen(false)} onMoved={mission => p.onMission?.(mission)} />}</Show>
        </Show>
      </div>
      <Show when={failedPreview()}>{preview =>
        <button type="button" class="under-loc fork-trigger" title="Inspect the failed fork. The original conversation remains current."
          onClick={() => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: `m:${preview().id}` }))}>
          Open {versionLabel(preview())} preview
        </button>
      }</Show>
      <Show when={newerVersion()}>{next =>
        <button type="button" class="under-loc fork-trigger"
          title="Viewing an earlier version. Open the transferred conversation."
          onClick={() => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: `m:${next().id}` }))}>
          Open {versionLabel(next())}
        </button>
      }</Show>
      <Show when={harnessName()}>
        <span class="under-sep" aria-hidden="true">·</span>
        <div class="fork-anchor under-harness-anchor">
          <Show when={!participant()} fallback={<span class="under-harness"><span class="under-label">{harnessName()}</span></span>}>
            <button class="under-harness fork-trigger" title="Transfer to another agent" aria-label="Transfer to another agent" onClick={() => { setTransferTarget(undefined); setForkOpen(true); }}><span class="under-label">{harnessName()}</span> <Ic.ChevronDown size={10} /></button>
            <Show when={forkOpen() && p.mission}>{m => <Suspense><ForkMission mission={m()} choices={harnessChoices(catalogMachine()).filter(c => !transferTarget() || c.backend.id === transferTarget())} onOpen={() => refreshDestinationCatalog(catalogMachine())} destination={p.destination} onClose={() => setForkOpen(false)} onFork={forked => { setForkOpen(false); p.onFork?.(forked); }} /></Suspense>}</Show>
          </Show>
        </div>
        <span class="under-sep" aria-hidden="true">·</span>
        <div class="under-model-wrap under-selected-model">
          <Show
            when={canChangeModel()}
            fallback={
              <span class="under-model" title={modelLabel()}>
                <span class="model-label">{modelLabel()}</span>
              </span>
            }
          >
            <button
              class={`under-model ${modelOpen() ? "on" : ""}`}
              disabled={saving()}
              title={modelLabel()}
              onClick={toggleModelPicker}
            >
              <span class="model-label">{modelLabel()}</span> <Ic.ChevronDown size={10} />
            </button>
            <Show when={modelOpen()}>
              <Picker label="Models" searchLabel="Search models" placement="top-start" selected={modelId()}
                items={modelPickerItems(models(), p.mission?.backend ?? "")}
                onClose={() => setModelOpen(false)} onSelect={value => void pickModel(value)}/>

            </Show>
          </Show>
        </div>
        <Show when={binding() && !participant()}>
          <LocalAccountPicker
            compact
            harness={p.mission?.backend}
            value={binding()?.accountSource === "core" ? "core" : "local"}
            coreAccount={binding()?.coreAccount}
            disabled={saving() || Boolean(p.mission && localRunActive(p.mission.id))}
            onSelectSource={source => void pickAccountSource(source)}
          />
        </Show>
        <Show when={efforts().length > 0}>
          <span class="under-sep" aria-hidden="true">·</span>
          <div class="under-effort-wrap under-model-wrap">
            {(() => {
              const label = () => effortLabel(effort(), p.mission?.backend, p.mission?.model_override);
              const parts = () => effortDisplayParts(effort(), p.mission?.backend, p.mission?.model_override);
              const renderLabel = () => (
                <span class="model-label">
                  <Show when={parts().prefix}><span class="under-verbose-prefix">{parts().prefix}</span></Show>
                  {parts().text}
                  <Show when={parts().suffix}><span class="under-verbose-suffix">{parts().suffix}</span></Show>
                </span>
              );
              return (
                <Show
                  when={canChangeEffort()}
                  fallback={
                    <span class="under-model" title={`Effort: ${label()}`}>
                      {renderLabel()}
                    </span>
                  }
                >
                  <button
                    class={`under-model ${effortOpen() ? "on" : ""}`}
                    disabled={saving()}
                    title={idle() ? "Reasoning effort for the next turn" : p.mission?.backend === "claudecode" ? "Reasoning effort · applies to the running session" : "Reasoning effort · applies from the next turn"}
                    aria-label={`Reasoning effort: ${label()}`}
                    onClick={() => setEffortOpen(!effortOpen())}
                  >
                    {renderLabel()} <Ic.ChevronDown size={10} />
                  </button>
                  <Show when={effortOpen()}>
                    <Picker label="Reasoning effort" searchable={false} placement="top-start" selected={effort() ?? ""}
                      items={[{id:"",label:defaultEffortLabel(p.mission?.backend,p.mission?.model_override)},...efforts().map(e => ({id:e,label:effortLabel(e)}))]}
                      onClose={() => setEffortOpen(false)} onSelect={value => void pickEffort(value)}/>

                  </Show>
                </Show>
              );
            })()}
          </div>
        </Show>
        <Show when={p.mission?.backend === "codex"}>
          <span class="under-sep" aria-hidden="true">·</span>
          <CodexSpeedPicker model={modelId()} value={missionSpeed(p.mission!)} missionId={p.mission!.id} local={catalogMachine()==="local"} disabled={saving() || participant()} onChange={tier=>{
            const mission=p.mission; if(!mission||saving()||participant())return;
            setSaving(true);
            void trackMissionSettings(mission.id, updateMissionSettings(mission.id,{service_tier:tier})).then(updated=>{if(missionSpeed(updated)!==tier)throw new Error('The backend did not save the selected speed. Update it before retrying.');const latest=p.mission&&p.mission.id===mission.id?p.mission:mission;p.onMission?.({...latest,service_tier:updated.service_tier,fast_mode:updated.fast_mode??latest.fast_mode,session_id:updated.session_id??latest.session_id,updated_at:updated.updated_at??latest.updated_at}, true);}).catch(e=>p.onError?.(launchError(e))).finally(()=>setSaving(false));
          }}/>
        </Show>
        <Show when={p.mission?.backend === "codex" && !participant()}><MissionCyber mission={p.mission!} active={p.active} onError={p.onError}/></Show>
      </Show>
      <Show when={dockPill()}>
        {(pill) => (
          <span class={`under-link-pill ${pill()[0]}`} role="status" title={pill()[2]}>
            <i aria-hidden="true" />
            <span class="under-link-label">{pill()[1]}</span>
          </span>
        )}
      </Show>
      <div class="ctx-wrap">
        <button class="ctx" title="Context used" onClick={() => setOpen(!open())}>
          <Ic.ContextRing pct={pct()} /> {pct()}%
        </button>
        <Show when={open()}>
          <Popover class="ctx-panel" label="Context" placement="top-end" onClose={() => setOpen(false)}>
            <div class="ctx-panel-h">
              <span>Context</span>
              <span class="ctx-panel-meta">{pct()}% · ~{formatTokens(used())} / {formatTokens(windowSize())}</span>
            </div>
            <div class="ctx-bar" aria-hidden="true">
              <i style={{ width: `${pct()}%` }} />
            </div>
            <div class="ctx-row">
              <span>Conversation</span>
              <span>{formatTokens(used())}</span>
            </div>
          </Popover>
        </Show>
      </div>
    </div>
  );
}

/** `p.initial` re-runs on every sidebar poll (any mission changing replaces the
 * list) and each merge builds a new object; an unchanged mission must not
 * notify the whole conversation view, which rewrote dock/badge attributes and
 * re-ran catalog loads several times a minute. */
const sameMission = (a: Mission | null, b: Mission | null) => a === b || (!!a && !!b && shallowEqual(a, b));

const handledSecretResumes = new Set<string>();

/**
 * Merge canonical transcript items with optimistic/outbox user messages and
 * local-run live output (`localActivities` / `localLiveText`).
 *
 * When `runActive` is false, any leftover `nativeTools` / `live` output belongs
 * to the finished turn in `canonical` (before newly projected follow-up user
 * messages), never after a follow-up that has not started running yet.
 */
export function mergeProjectedViewItems(args: {
  canonical: StreamItem[];
  projected: StreamItem[];
  nativeTools: StreamItem[];
  live: string;
  liveKey: string;
  runActive: boolean;
  busy: boolean;
}): StreamItem[] {
  const { canonical, projected, nativeTools, live, liveKey, runActive, busy } = args;
  const base = runActive && projected.length ? [...canonical, ...projected] : canonical;
  let withNativeTools = base;
  if (nativeTools.length) {
    let lastUserIdx = -1;
    for (let i = base.length - 1; i >= 0; i--) { const it = base[i]; if (it.kind === "user" && !it.queued) { lastUserIdx = i; break; } }
    let hasCanonicalToolsAfterUser = false;
    for (let i = lastUserIdx + 1; i < base.length; i++) {
      if (base[i].kind === "tool" || base[i].kind === "think") { hasCanonicalToolsAfterUser = true; break; }
    }
    if (!hasCanonicalToolsAfterUser) {
      const copy = [...base];
      let insertAt = copy.length;
      for (let i = copy.length - 1; i > lastUserIdx; i--) {
        if (copy[i].kind === "text") insertAt = i;
        else break;
      }
      copy.splice(insertAt, 0, ...nativeTools);
      withNativeTools = copy;
    }
  }
  // The server rewrites a local run's reply in place without re-emitting it,
  // so a transcript fetched mid-run holds a prefix of the live text.
  let stale = -1;
  for (let i = withNativeTools.length - 1; i >= 0 && withNativeTools[i].kind !== "user"; i--) {
    const item = withNativeTools[i];
    if (item.kind === "text" && live.startsWith(item.text)) { stale = i; break; }
  }
  const liveItem = { kind: "text" as const, key: liveKey, text: live, live: runActive };
  const withLive = !live || withNativeTools.some(item => item.kind === "text" && item.text === live) ? withNativeTools
    : stale >= 0 ? withNativeTools.map((item, i) => i === stale ? liveItem : item)
    : [...withNativeTools, liveItem];
  const combined = !runActive && projected.length ? [...withLive, ...projected] : withLive;
  if (busy) return combined;
  // Terminal mission: force-close any bubble left open by a dropped
  // assistant_message finalizer.
  if (!combined.some((i) => i.kind === "text" && i.live)) return combined;
  return combined.map((i) => (i.kind === "text" && i.live ? { ...i, live: false } : i));
}

export function MissionView(p: Parameters<typeof NativeMissionView>[0]) {
  const [resolved, setResolved] = createSignal<Mission | null>(
    applyWarmMissionPatch(p.initial, { preserveSettings: Boolean(p.id && inflightSettings.has(p.id)) }),
    { equals: sameMission },
  );
  const [error, setError] = createSignal("");
  createEffect(() => {
    const init = p.initial;
    if (init) {
      setResolved(prev =>
        applyWarmMissionPatch(mergeIncomingMission(prev, init), {
          preserveSettings: inflightSettings.has(init.id),
        }),
      );
    }
  });
  const handleMission = (next: Mission | null, authoritative = false) => {
    if (next) {
      if (authoritative) clearWarmMissionSettingsPatch(next.id);
      setResolved(prev => (authoritative ? { ...prev, ...next, history: next.history?.length ? next.history : (prev?.history ?? []) } : mergeIncomingMission(prev, next)));
    }
    p.onMission?.(next, authoritative);
  };
  onMount(() => {
    if (p.id) void loadTranscript(p.id).catch(swallow("mission.loadTranscript", { mission: p.id }));
    if (!resolved()) void getMission(p.id, { includeHistory: false }).then(setResolved).catch(e => setError(String(e)));
  });
  const canRenderBody = () => Boolean(resolved()) || (!error() && (transcriptVersion(), Boolean(peekTranscript(p.id)?.items.length)));
  return <Show when={canRenderBody()} fallback={<><ErrorToast error={error()} title="Couldn’t load the conversation" action={{ label: "Retry", run: () => { setError(""); return getMission(p.id, { includeHistory: false }).then(setResolved).catch(e => setError(String(e))); } }} onDismiss={() => setError("")} /><ConversationSkeleton /></>}><Show when={resolved()?.backend?.startsWith("cloud_")} fallback={<NativeMissionView {...p} initial={resolved() ?? undefined} onMission={handleMission} />}>{(() => { const mod = peekCloudAgentsModule(); return mod ? <mod.CloudConversation id={p.id} active={p.active} onMission={handleMission} onOpenMission={p.onFork} /> : <Suspense fallback={<ConversationSkeleton />}><LazyCloudConversation id={p.id} active={p.active} onMission={handleMission} onOpenMission={p.onFork} /></Suspense>; })()}</Show></Show>;
}

/** After this long, a transcript read counts as stalled: show live events and offer a retry. */
const READ_STALL_MS = 8000;

export function NativeMissionView(p: { id: string; active?: boolean; launch?:LaunchReceipt; launchError?:string; onRetryLaunch?:()=>void; onDiscardLaunch?:()=>void; onPlan?: (id:string,data:PlanProgressData | undefined)=>void; onContext?: (id: string, pct: number | null) => void; initial?: Mission; remoteLaunchCapability?: RemoteLaunchCapability | null; onMission?: (mission: Mission | null, authoritative?: boolean) => void; onFork?: (mission: Mission) => void }) {
  const boundMissionId = p.id;
  const staleMission = () => disposed || Boolean(boundMissionId && p.id !== boundMissionId);
  const receipt = p.launch ?? recalledLaunch(p.id);
  let disposed=false;
  const isSlotActive = createMemo(() => p.active !== false);
  onCleanup(()=>{disposed=true;});
  createEffect(()=>{if(p.id && isSlotActive())onCleanup(retainTranscript(p.id));});
  const cached = p.id ? peekReadyTranscript(p.id) ?? (peekTranscript(p.id)?.detailsPending ? peekTranscript(p.id) : undefined) : undefined;
  const [mission, setMission] = createSignal<Mission | null>(
    applyWarmMissionPatch(p.initial, { preserveSettings: Boolean(p.id && inflightSettings.has(p.id)) }),
    { equals: sameMission },
  );
  const participant = createMemo(() => isMissionParticipant(mission()));
  let authoritativeOnce = false;
  const applyDockMission = (next: Mission, authoritative = false) => {
    clearWarmMissionSettingsPatch(next.id);
    authoritativeOnce = authoritative;
    setMission(prev => (authoritative ? { ...prev, ...next, history: next.history?.length ? next.history : (prev?.history ?? []) } : next));
  };
  createEffect(()=>{
    const init = p.initial;
    if (init) {
      setMission(prev =>
        applyWarmMissionPatch(mergeIncomingMission(prev, init), {
          preserveSettings: inflightSettings.has(init.id),
        }),
      );
    }
  });
  createEffect(() => {
    const m = mission();
    if (p.active === false) return;
    const auth = authoritativeOnce;
    authoritativeOnce = false;
    p.onMission?.(m, auth);
  });
  onCleanup(() => { if (p.active !== false) p.onMission?.(null); });
  const [items, setItems] = createSignal<StreamItem[]>(cached?.items ?? []);
  const [liveGoal, setLiveGoal] = createSignal<RemoteGoalProjection>();
  const [awaiting, setAwaiting] = createSignal(!cached || !!cached.detailsPending);
  createEffect(on(transcriptVersion, () => {
    if (!awaiting() || staleMission()) return;
    const ready = peekReadyTranscript(p.id);
    if (ready) {
      if (replaying && !ready.items.length) return;
      setItems(reuseUnchanged(items(), ready.items));
      setAwaiting(false);
      return;
    }
    const preview = peekTranscript(p.id);
    if (preview?.detailsPending) {
      const hadItems = items().length > 0;
      setItems(reuseUnchanged(items(), preview.items));
      if (!hadItems && preview.items.length > 0 && !hasPendingSearchTarget(p.id)) {
        queueMicrotask(() => { if (!disposed && !hasPendingSearchTarget(p.id)) landAtBottom(); });
      }
    }
  }));
  const [detailError, setDetailError] = createSignal<string | null>(null);
  const [transcriptError, setTranscriptError] = createSignal<string | null>(null);
  const error = () => transcriptError() ?? detailError();
  const [queueError, setQueueError] = createSignal<string | null>(cached?.queueError ?? null);
  const [sendError, setSendError] = createSignal<string | null>(null);
  // Core answers 502/503 for a few seconds while a deploy restarts it; the send retries meanwhile.
  const [coreRestarting, setCoreRestarting] = createSignal(false);
  const [checkpoints, setCheckpoints] = createSignal<CheckpointMeta[]>([]);
  const [pendingCheckpointRevert, setPendingCheckpointRevert] = createSignal<CheckpointMeta | null>(null);
  const [revertingCheckpoint, setRevertingCheckpoint] = createSignal(false);
  createEffect(() => {
    const id = p.id;
    const cwd = localBinding(id)?.cwd ?? mission()?.working_directory ?? "";
    const status = mission()?.status;
    if (!id || !cwd.trim()) {
      setCheckpoints([]);
      return;
    }
    if (p.active === false) return;
    let current = true;
    const timer = setTimeout(() => {
      if (!current) return;
      void listMissionCheckpoints(id, cwd)
        .then((rows) => { if (current && status !== undefined) setCheckpoints(rows); })
        .catch(() => { if (current) setCheckpoints([]); });
    }, 80);
    onCleanup(() => {
      current = false;
      clearTimeout(timer);
    });
  });
  const confirmRevertCheckpoint = async () => {
    const target = pendingCheckpointRevert();
    const id = boundMissionId || p.id;
    if (!target || !id || revertingCheckpoint()) return;
    setRevertingCheckpoint(true);
    try {
      const cwd = localBinding(id)?.cwd ?? mission()?.working_directory ?? undefined;
      await restoreMissionCheckpoint(id, target.ref, cwd);
      setPendingCheckpointRevert(null);
      window.dispatchEvent(new Event("orb:refresh"));
    } catch (e) {
      setSendError(e instanceof Error ? e.message : String(e));
    } finally {
      setRevertingCheckpoint(false);
    }
  };
  const drafts = createOptimisticList<{id:ReturnType<typeof crypto.randomUUID>;text:string; images:DraftImage[];attached?:boolean;waiting:boolean;postedAt:number;failed?:boolean;staged?:string;journal?:string;stored?:()=>Promise<boolean>;detached?:boolean;retry?:()=>void}>();
  const optimisticList = drafts.items;
  const failedDraft = () => optimisticList().find(item => item.failed);
  const composerOwned = new Set<string>();
  // Only an observed identity can override an ambiguous HTTP failure.
  // Removing a projection (including explicit cancellation) proves nothing.
  const activeSends = new Map<string, { confirmed: boolean }>();
  let sendChain: Promise<void> = Promise.resolve();
  const countDeliveredUserTurns = () => {
    let count = 0;
    for (const item of items()) if (item.kind === "user" && !item.queued) count++;
    return count;
  };
  const beginSend = (draft: {text:string; images:DraftImage[]; stored?:()=>Promise<boolean>; replaces?:ReturnType<typeof crypto.randomUUID>} | null, id?: ReturnType<typeof crypto.randomUUID>) => {
    if (!id) return;
    if (!draft) {
      if (composerOwned.delete(id) && !drafts.find(id)?.journal) {
        drafts.remove(id);
        if (p.id) endHandoff(p.id, id);
      }
      return;
    }
    if (editingQueued()) return;
    const postedAfterSeq = countDeliveredUserTurns();
    const postedAt = Date.parse(mission()?.updated_at ?? "");
    const enqueueStep = stepFollowupEnqueueOptimistic({
      serverRev: 1,
      clientMsgId: id,
      postedAfterSeq,
      alreadyDelivered: items().some(i => i.kind === "user" && !i.queued && i.messageId === id),
    });
    if (!enqueueStep.admitted) return;
    if (draft.replaces) drafts.remove(draft.replaces);
    composerOwned.add(id);
    setSendError(null);
    const waiting = busy() || drafts.inFlightOtherThan(id);
    drafts.upsert({ ...draft, id, waiting, postedAt });
    if (!waiting) {
      if (p.id && !clientPlaced() && !editingQueued()) beginHandoff(p.id, id);
      pin.pin();
    }
  };
  createEffect(()=>{
    const userItems = items().filter((i): i is Extract<StreamItem, { kind: "user" }> => i.kind === "user");
    const canonicalUserIds = new Set(
      userItems
        .filter(i => !i.queued && i.messageId)
        .map(i => i.messageId!),
    );
    const ids=new Set([
      ...userItems.map(i=>i.messageId??''),
      ...remoteQueuedIds(),
      ...queuedLocalMessages(p.id).map(row=>row.id),
      ...acceptedLocalMessages(p.id).map(row=>row.id),
    ]);
    for (const [id, attempt] of activeSends) {
      if (ids.has(id)) attempt.confirmed = true;
    }
    for (const draft of optimisticList()) {
      if (draft.journal && ids.has(draft.id)) {
        void retireRemoteSend(draft.journal, draft.id, draft.id).catch(swallow("mission.confirmEcho"));
      }
    }
    // Remove the projection only after its canonical identity is visible.
    if (drafts.reconcile(ids) && !optimisticList().some(item => item.failed)) {
      setSendError(null);
    }
    // Only retire accepted local outbox rows once the canonical transcript
    // actually contains their delivered user_message; passing `ids` here
    // included `acceptedLocalMessages` itself and evicted them immediately.
    forgetAcceptedLocalMessages(canonicalUserIds);
  });
  let sideQuestions: SideQuestionsHandle | undefined;
  let remoteQueue: RemoteQueueHandle | undefined;
  const sidePanel = useSidePanel();
  const [sideQuestionsRequested, setSideQuestionsRequested] = createSignal(false);
  const [sideQuestionsMounted, setSideQuestionsMounted] = createSignal(false);
  const shouldMountSideQuestions = createMemo(() => {
    if (!p.id) return false;
    if (sideQuestionsRequested()) return true;
    const key = sideQuestionKey(p.id);
    return Boolean(peekSideQuestionOpen(key) || peekSavedSideQuestion(key));
  });
  let pendingSideOpen = false;
  let pendingSideAsk:
    | {
        args: Parameters<SideQuestionsHandle["ask"]>;
        resolve: (value: boolean) => void;
      }
    | undefined;
  const attachSideQuestionsHandle = (handle: SideQuestionsHandle | undefined) => {
    sideQuestions = handle;
    setSideQuestionsMounted(Boolean(handle));
    if (!handle) return;
    if (pendingSideOpen) {
      pendingSideOpen = false;
      queueMicrotask(() => {
        if (sideQuestions !== handle) return;
        handle.open();
      });
    }
    if (pendingSideAsk) {
      const queued = pendingSideAsk;
      pendingSideAsk = undefined;
      queueMicrotask(() => {
        if (sideQuestions !== handle) {
          queued.resolve(false);
          return;
        }
        void Promise.resolve(handle.ask(...queued.args)).then(queued.resolve, () => queued.resolve(false));
      });
    }
  };
  const openSideQuestions = () => {
    if (sideQuestions) {
      sideQuestions.open();
      return;
    }
    pendingSideOpen = true;
    setSideQuestionsRequested(true);
  };
  const askSideQuestion = (...args: Parameters<SideQuestionsHandle["ask"]>): Promise<boolean> => {
    if (sideQuestions) return sideQuestions.ask(...args);
    return new Promise<boolean>((resolve) => {
      pendingSideAsk?.resolve(false);
      pendingSideAsk = { args, resolve };
      setSideQuestionsRequested(true);
    });
  };
  createEffect(on(() => p.id, () => {
    setSideQuestionsRequested(false);
    pendingSideOpen = false;
    pendingSideAsk?.resolve(false);
    pendingSideAsk = undefined;
  }, { defer: true }));
  createEffect(() => {
    if (!shouldMountSideQuestions()) {
      sideQuestions = undefined;
      setSideQuestionsMounted(false);
    }
  });
  // Keep the `/btw` toolbar button and `⌘⇧J` shortcut active until the lazy
  // `SideQuestions` chunk actually mounts and registers its own handle, and
  // reconcile the shared `FilePanel` side-column visibility for this mission.
  createEffect(() => {
    const id = p.id;
    if (!id || !isSlotActive() || sideQuestionsMounted()) return;
    const sideKey = sideQuestionKey(id);
    const unregister = sidePanel?.register({
      open: () => {
        rememberSideQuestionOpen(sideKey, true);
        pendingSideOpen = true;
        setSideQuestionsRequested(true);
        if (!sidePanel.visible()) sidePanel.show();
      },
      close: () => {
        rememberSideQuestionOpen(sideKey, false);
        pendingSideOpen = false;
        sidePanel.hide({ restore: true });
      },
    });
    const hinted = consumeSideQuestionOpenHint(sideKey);
    const knownOpen = peekSideQuestionOpen(sideKey);
    if (hinted || knownOpen) {
      if (hinted) rememberSideQuestionOpen(sideKey, true);
      setSideQuestionsRequested(true);
      sidePanel?.show(hinted ? undefined : { restore: true });
    } else if (!pendingSideOpen && !pendingSideAsk) {
      sidePanel?.hide({ restore: true });
    }
    onCleanup(() => {
      unregister?.();
    });
  });
  // Auto-mount the lazy `SideQuestions` chunk if a persisted side thread is
  // already marked open or pending in storage (e.g. reload or test fixture).
  createEffect(() => {
    const id = p.id;
    if (!id || !isSlotActive() || shouldMountSideQuestions()) return;
    const sideKey = sideQuestionKey(id);
    let cancelled = false;
    void readSideQuestion(sideKey).then(saved => {
      if (cancelled || !saved) return;
      if (saved.open || saved.pending) setSideQuestionsRequested(true);
    });
    onCleanup(() => {
      cancelled = true;
    });
  });
  onCleanup(() => {
    sideQuestions = undefined;
    pendingSideAsk?.resolve(false);
    pendingSideAsk = undefined;
    pendingSideOpen = false;
  });
  const [sideRevision,setSideRevision] = createSignal<{text:string;append:boolean;images?:DraftImage[]}>();
  const queuedEdit = createQueuedEdit({setRevision:setSideRevision,onError:message=>setSendError(message)});
  const editingQueued = queuedEdit.editing;
  const sendQueueFromComposer = () => {
    if (editingQueued()) return;
    if (clientPlaced()) {
      if (!queuedLocalMessages(p.id).some(row => row.state === "queued" && row.waiting)) return;
      void sendQueuedNow(p.id).catch(e => setSendError(e instanceof Error ? e.message : String(e)));
      return;
    }
    if (remoteQueue?.hasQueued()) {
      void remoteQueue.sendNow().catch(e => setSendError(e instanceof Error ? e.message : String(e)));
    }
  };
  const editFirstQueued = () => {
    if (editingQueued()) return;
    if (clientPlaced()) {
      const first = queuedLocalMessages(p.id).find(row => row.waiting && row.state === "queued" && !row.error);
      if (first) void queuedEdit.start({ id: first.id, text: first.text });
      return;
    }
    remoteQueue?.editFirst();
  };
  // Waiting messages go first: they are what the user asked for next. With none, the agent continues its work.
  const resume = () => {
    if (queuedLocalMessages(p.id).length) return sendQueuedNow(p.id).catch(e => setSendError(e instanceof Error ? e.message : String(e)));
    return sendMsg(resumePrompt, [], []);
  };
  const [pickers, setPickers] = createSignal<RecoveryPickers>();
  const recoveryActions = (text: string, key?: string) => {
    const backend = () => mission()?.backend;
    const target = () => backend() === "opencode" ? "pi" : "opencode";
    const googlePlan = () => isGooglePlanSignInFailure(text) && !participant() && !busy() && !working() &&
      (!key || (hasMissionFailure() && latestTurnError() === key)) &&
      !(clientPlaced() && localBinding(p.id)?.accountSource === "local") &&
      (backend() === "opencode" || backend() === "pi");
    const daybreakHardwareKey = () => isDaybreakHardwareKeyError(text) && !participant() && !busy() && !working() &&
      (!key || latestTurnError() === key) &&
      !(clientPlaced() && localBinding(p.id)?.accountSource === "local");
    return <>
      <Show when={googlePlan()}>
        <Suspense><GooglePlanRecovery harness={backend() as "opencode" | "pi"}
          onChangeModel={pickers()?.canChangeModel() ? pickers()!.changeModel : undefined}
          onSwitch={pickers()?.canSwitch(target()) ? () => pickers()?.switchTo(target()) : undefined}
        /></Suspense>
      </Show>
      <Show when={daybreakHardwareKey()}>
        <Suspense><DaybreakHardwareKeyRecovery /></Suspense>
      </Show>
    </>;
  };
  const [followAttach, setFollowAttach] = createSignal<AttachChip[]>([]);
  let olderErrorUntil = 0;
  const filled = new Set<string>();
  const older = (force = false) => {
    const el = scroller;
    if (!el || disposed || olderPending || syncing() || awaiting() || hasPendingSearchTarget(p.id)) return;
    const ready = peekReadyTranscript(p.id);
    if (!ready?.hasOlder || (!force && performance.now() < olderErrorUntil)) return;
    if (!force) {
      const cursor = ready.gaps?.at(-1)?.to_seq ?? ready.diskStartIdx ?? ready.before;
      if (cursor == null || !el.clientHeight || el.scrollHeight > el.clientHeight || filled.size >= 2) return;
      const key = String(cursor);
      if (filled.has(key)) return;
      filled.add(key);
    }
    void loadOlder().then(() => {
      olderErrorUntil = 0;
      requestAnimationFrame(() => older());
    }).catch(e => { olderErrorUntil = performance.now() + 1500; setTranscriptError(String(e)); });
  };
  let lastScrollTop = 0;
  const onScrollOlder = () => {
    const top = scroller?.scrollTop ?? 0;
    if (top < lastScrollTop && top < 600) older(true);
    lastScrollTop = top;
  };
  const pin = createPinnedScroll({ key: () => p.id, onResize: () => older(false), onUpwardAtTop: () => older(true) });
  const { landAtBottom, scrollIfPinned } = pin;
  let scroller: HTMLDivElement | undefined;
  createEffect(()=>{if(p.id && p.active !== false)cacheRemember(`m:${p.id}`);});
  pin.observe();
  onMount(() => {
    if (!scroller) return;
    scroller.addEventListener('scroll',onScrollOlder,{passive:true});onCleanup(()=>scroller?.removeEventListener('scroll',onScrollOlder));
  });

  // A stream status is newer than any mission read started before it: such a
  // read (possibly shared with an earlier caller) would put the previous turn's
  // failed status and ended job back for a moment, the red flash after a send.
  let statusSeen = 0;
  let streamHealthy = false;
  let handledStreamStatus: string | null = null;
  let refreshInFlight: Promise<void> | undefined;
  let refreshCount = 0;
  let refreshInFlightFresh = false;
  let refreshInFlightStatusSeen = -1;
  let refreshAgainFresh = false;
  const isLiveStreamSettled = (status: string): boolean => {
    if (!p.id || clientPlaced()) return false;
    if (!["completed", "done", "awaiting_user", "waiting_user"].includes(status)) return false;
    const curItems = items();
    const isCompleted = status === "completed" || status === "done";
    return (
      streamHealthy &&
      isMissionWarmLive(p.id) &&
      !hasOpenTranscriptItems(curItems) &&
      !isTranscriptBehindMission(peekReadyTranscript(p.id), mission()) &&
      hasSettledTurnReply(curItems, { allowNonCompletedError: !isCompleted })
    );
  };
  // Only transient background reads may defer to an in-progress archive notice.
  // Never hide writes, manual retries, or errors on unrelated conversations.
  const archiveOwnsTimeout = (e: unknown) => {
    if (!(e instanceof RequestTimeoutError)) return false;
    const access = transferAccess();
    const t = access?.transferForSource(p.id) ?? access?.transferForDestination(p.id);
    return t && (t.archiveState === "archiving" || hasToast(`transfer-archive:${t.sourceId}`));
  };
  const refresh = async (fresh = false) => {
    if (!p.id) return;
    refreshCount++;
    if (refreshInFlight) {
      if (fresh && refreshInFlightFresh && statusSeen === refreshInFlightStatusSeen) {
        return refreshInFlight;
      }
      if (fresh) refreshAgainFresh = true;
      await refreshInFlight;
      if (disposed || fresh) return;
    }
    const since = statusSeen;
    const resolveGap = pendingMissionDetailRefresh(p.id);
    refreshInFlightFresh = fresh || !!resolveGap;
    refreshInFlightStatusSeen = since;
    refreshAgainFresh = false;
    const run = (async () => {
      try {
        if (mission()?.local_sync_local_only) {
          const local = (await import("../localOrigins").then(m => m.localOrigins(p.id)).catch(() => [])).find(m => m.id === p.id);
          if (local) {
            if (disposed || since !== statusSeen) return;
            setMission(prev => mergeIncomingMission(prev, local));
            setDetailError(null);
            return;
          }
        }
        const next = await getMission(p.id, { fresh: fresh || !!resolveGap, includeHistory: false });
        if (disposed || since !== statusSeen) return;
        setMission(prev => mergeIncomingMission(prev, next));
        resolveGap?.();
        setDetailError(null);
      } catch (e) {
        if (fresh || !archiveOwnsTimeout(e)) setDetailError(e instanceof Error ? e.message : String(e));
      } finally {
        refreshInFlight = undefined;
        refreshInFlightFresh = false;
        if (!disposed && refreshAgainFresh) {
          refreshAgainFresh = false;
          void refresh(true);
        }
      }
    })();
    refreshInFlight = run;
    return run;
  };

  // Rebuild the transcript from the stored event log (initial load and
  // resync after stream lag). Stored rows map onto the live event shapes,
  // so the same reducer handles both.
  // Live events that arrive while a replay is in flight would be clobbered
  // by the replay's setItems; hold them and fold them in afterwards.
  const [remoteQueuedIds,setRemoteQueuedIds]=createSignal<string[]>([]);
  const [remoteLiveEdits,setRemoteLiveEdits]=createSignal<{id:string;content:string;at:number}[]>([]);
  let remoteLiveClock=0;
  const reconcileRemoteQueue=(ids:string[])=>{
    const removed=new Set(remoteQueuedIds().filter(id=>!ids.includes(id)));
    setRemoteQueuedIds(ids);
    if(!removed.size)return;
    setItems(previous=>removeUsers(previous,item=>!!item.queued&&!!item.messageId&&removed.has(item.messageId)));
    liveEvents=liveEvents.filter(event=>event.type!=="user_message"||!event.data?.queued||!removed.has(String(event.data?.id)));
    void resync(true);
  };
  let replaying = false;
  let syncRun = 0;
  const [syncStale, setSyncStale] = createSignal(false);
  /** The transcript was read at least once, so an empty turn really is empty. */
  const [activityRead, setActivityRead] = createSignal(false);
  const [readStalled, setReadStalled] = createSignal(false);
  const [syncing, setSyncing] = createSignal(false);
  let refreshAgain: false | "fresh" | "full" = false;
  const [refreshing, setRefreshing] = createSignal(false);
  let held: StreamEvent[] = [];
  let liveEvents:StreamEvent[]=[];
  const applyLiveBatch = (evs: StreamEvent[]) => {
    if (!evs.length) return;
    const queuedUpdates: { id: string; content: string; at: number }[] = [];
    for (const ev of evs) {
      if (ev.type === "user_message" && ev.data?.queued === true && typeof ev.data.id === "string" && typeof ev.data.content === "string" && ev.data.id && ev.data.content) {
        queuedUpdates.push({ id: ev.data.id, content: ev.data.content, at: ++remoteLiveClock });
      }
    }
    if (queuedUpdates.length) setRemoteLiveEdits(previous => [...previous, ...queuedUpdates]);
    liveEvents.push(...evs);
    setItems((cur) => {
      const projected = timed("reduce event", () => applyStreamEvents(cur, evs));
      const next = applyLiveEventsToTranscriptCache(p.id, evs, projected)?.items ?? projected;
      if (next !== cur) {
        queueMicrotask(()=>{if(!disposed){scrollIfPinned();scroller?.dispatchEvent(new Event("orb:transcript-change",{bubbles:true}));}});
      }
      return next;
    });
  };
  const applyLive = (ev: StreamEvent) => applyLiveBatch([ev]);
  const resync = async (fresh = false, forceFull = false) => {
    if(disposed||!p.id)return;
    if (replaying) {
      if (forceFull) refreshAgain = "full";
      else if (fresh && !refreshAgain) refreshAgain = "fresh";
      return;
    }
    replaying = true;
    const run = ++syncRun;
    // Closed, or a retry took over from this read.
    const superseded = () => disposed || run !== syncRun;
    setSyncing(true);
    held = [];
    // Live events wait for the history they follow. A stalled read must not hide them.
    const stall = setTimeout(() => {
      if (superseded()) return;
      setReadStalled(true);
      applyLiveBatch(held);
      held = [];
    }, READ_STALL_MS);
    let history: StreamEvent[] = [];
    try {
      if (mission()?.local_sync_pending) {
        const localPendingRow = (await import("../localOrigins").then(m => m.localOrigins(p.id)).catch(() => [])).find(m => m.id === p.id);
        if (superseded()) return;
        if (localPendingRow?.local_sync_pending) {
          const outbox = [...acceptedLocalMessages(p.id), ...queuedLocalMessages(p.id).filter(row => !row.error && (!row.waiting || row.state === "accepted" || row.state === "dispatching"))];
          const events = localHistoryToStreamEvents(p.id, localPendingRow.history, outbox);
          setItems(reuseUnchanged(items(), applyStreamEvents([], events)));
          setQueueError(null);
          setTranscriptError(null);
          return;
        }
        setMission(prev => (prev ? { ...prev, local_sync_pending: false, local_sync_error: null } : prev));
      }
      const snap = await (fresh ? refreshTranscript(p.id, forceFull) : loadTranscript(p.id));
      if(superseded())return;
      let baseItems = snap.items;
      history = snap.stream;
      if (clientPlaced()) {
        const localRow = (await import("../localOrigins").then(m => m.localOrigins(p.id)).catch(() => [])).find(m => m.id === p.id);
        if (superseded()) return;
        const outbox = [...acceptedLocalMessages(p.id), ...queuedLocalMessages(p.id).filter(row => !row.error && (!row.waiting || row.state === "accepted" || row.state === "dispatching"))];
        const mergedLocal = reconcileLocalOriginEvents(p.id, snap.stream, localRow?.history, outbox);
        if (mergedLocal) {
          history = mergedLocal;
          baseItems = applyStreamEvents([], mergedLocal);
        }
      }
      liveEvents=heldAfterHistory(history,liveEvents);
      // Absence from a queue snapshot is not proof of delivery: the event
      // logger can lag dequeue. Keep known pending entries until their ID is
      // explicitly delivered, including while a reconnect replay is in flight.
      const queuedUsers = queuedUserEvents(items());
      let next = applyStreamEvents(baseItems, [...liveEvents, ...queuedUsers]);
      next = reuseUnchanged(items(), next);
      const curMission = mission();
      const stampUpdatedAt =
        fresh && !isMissionDirtyWhileUnfocused(p.id)
          ? (snap.missionUpdatedAt ?? (curMission?.updated_at || undefined))
          : snap.missionUpdatedAt;
      const joined = putTranscript(p.id, {
        ...snap,
        items: next,
        ...(stampUpdatedAt ? { missionUpdatedAt: stampUpdatedAt } : {}),
      });
      setItems(reuseUnchanged(items(), joined?.items ?? next));
      setQueueError(snap.queueError ?? null);
      setTranscriptError(snap.answerIncomplete ? "The final answer is still missing. Retry to reload the saved conversation." : null);
      setSyncStale(false);
      setActivityRead(true);
    } catch (e) {
      const local=(await import("../localOrigins").then(m=>m.localOrigins()).catch(()=>[])).find(m=>m.id===p.id);
      if(superseded())return;
      if(local){
        const outbox = [...acceptedLocalMessages(p.id), ...queuedLocalMessages(p.id).filter(row => !row.error && (!row.waiting || row.state === "accepted" || row.state === "dispatching"))];
        const events = localHistoryToStreamEvents(p.id, local.history, outbox);
        setItems(applyStreamEvents([], events));setTranscriptError(null);setSyncStale(false);
      }else if(isTransientNetworkError(e) && items().length > 0){
        // Keep the already-loaded conversation quiet during transient gateway/network blips;
        // the status poll reconciles automatically once Core is reachable again.
        setSyncStale(true);
      }else setTranscriptError(e instanceof Error ? e.message : String(e));
    } finally {
      clearTimeout(stall);
      if (run !== syncRun) return;
      replaying = false;
      setReadStalled(false);
      setSyncing(false);
      if(disposed)return;
      setAwaiting(false);
      requestAnimationFrame(() => older());
      if (!hasPendingSearchTarget(p.id)) landAtBottom();
      const queued = held;
      held = [];
      applyLiveBatch(heldAfterHistory(history, queued));
      if (refreshAgain) { const full = refreshAgain === "full"; refreshAgain = false; void resync(true, full); }
    }
  };

  const joinThoughts = async () => {
    const pieces = await import("../thoughtPieces");
    if (!disposed) setItems(current => pieces.joinCachedThoughts(p.id, mission()?.backend, current));
  };
  createEffect(() => { if (activityRead() && mission()?.backend) void joinThoughts(); });
  const retryRead = () => {
    if (readStalled()) {
      syncRun++;
      replaying = refreshAgain = false;
      setReadStalled(false);
      abandonTranscriptRead(p.id);
    }
    return Promise.all([refresh(true), resync(true)]);
  };

  // A terminal snapshot from polling reconciles durable output; a one-shot
  // status update already handled by the live stream does not double-trigger
  // `resync(true)`, and clears immediately so later transitions are never suppressed.
  createEffect(on(() => mission()?.status, (status, prev) => {
    const handled = handledStreamStatus;
    handledStreamStatus = null;
    if (!p.id || p.active === false || !status || !prev || prev === status) return;
    if (missionPhase({ status } as Mission, false).moving) return;
    if (handled === status) return;
    if (isLiveStreamSettled(status)) return;
    void resync(true);
  }, { defer: true }));

  let olderPending:Promise<void>|undefined;
  const loadOlder=()=>{
    if(olderPending)return olderPending;
    olderPending=(async()=>{
      const snap=await loadOlderTranscript(p.id);
      if(disposed)return;
      const queuedUsers = queuedUserEvents(items());
      pin.captureAnchor();
      const next = applyStreamEvents(snap.items, [...heldAfterHistory(snap.stream,liveEvents), ...queuedUsers]);
      setItems(reuseUnchanged(items(), next));
      void joinThoughts();
      pin.settle();
    })().finally(()=>olderPending=undefined);
    return olderPending;
  };
  const needsPrepareSearch=()=>{
    if(!p.id||disposed)return false;
    const ready=peekReadyTranscript(p.id);
    return Boolean((ready?.diskStartIdx&&ready.diskStartIdx>0)||(ready?.hasOlder&&!ready.spineComplete));
  };
  const prepareSearch=async(signal:AbortSignal)=>{
    if(!p.id||disposed||signal.aborted||!needsPrepareSearch())return;
    const snap=await prepareTranscriptSearch(p.id,signal);
    if(disposed||signal.aborted)return;
    const next = applyStreamEvents(snap.items, [...heldAfterHistory(snap.stream, liveEvents), ...queuedUserEvents(items())]);
    setItems(reuseUnchanged(items(), next));
  };
  // Core rewrites a local run's reply in place and never streams it, so a
  // transcript read mid-run stays partial. Re-read once the native worker
  // (2s cadence) has posted the final snapshot.
  // A memo notifies only on real transitions: rewriting the same inactive
  // state must not rerun the effect and cancel the pending re-reads.
  const localActive = createMemo(() => localRunActive(p.id));
  createEffect(on(localActive, (active, was) => {
    if (active || !was) return;
    const timers = [3000, 8000].map(ms => setTimeout(() => void resync(true), ms));
    onCleanup(() => timers.forEach(clearTimeout));
  }));

  let prevSyncedId: string | undefined;
  createEffect(on(()=>[p.id, isSlotActive()] as const, ([id, isActive]) => {
    if (id !== prevSyncedId) {
      prevSyncedId = id;
      handledStreamStatus = null;
      setRemoteLiveEdits([]);
    }
    if(!id || !isActive)return;
    let reloadInFlight = false;
    const reload = async (ev?: Event) => {
      if (p.active === false || reloadInFlight) return;
      const manual = Boolean((ev as CustomEvent<{ manual?: boolean }> | undefined)?.detail?.manual);
      reloadInFlight = true;
      if (manual) setRefreshing(true);
      try { await Promise.all([refresh(), resync(true, manual)]); }
      finally {
        reloadInFlight = false;
        if (manual) setRefreshing(false);
      }
    };
    window.addEventListener("orb:refresh", reload);
    onCleanup(() => window.removeEventListener("orb:refresh", reload));
    setMission(old =>
      old ? applyWarmMissionPatch(old, { preserveSettings: inflightSettings.has(id) }) : old,
    );
    const warmLiveOnMount = isMissionWarmLive(id);
    const readyOnMount = peekReadyTranscript(id);
    if (readyOnMount) {
      setItems(cur => reuseUnchanged(cur, readyOnMount.items));
      setAwaiting(false);
    }
    const statusOnMount = mission()?.status ?? "";
    const isSettledStatusOnMount = ["completed", "done", "awaiting_user", "waiting_user"].includes(statusOnMount);
    const isCompletedOnMount = statusOnMount === "completed" || statusOnMount === "done";
    const staleAgainstMissionOnMount = isTranscriptBehindMission(readyOnMount, mission());
    const hasSettledOutputOnMount = (() => {
      if (!readyOnMount) return false;
      const list = readyOnMount.items;
      // A cached transcript with an unfinished tool, thinking block, or live
      // text is never settled on a stopped/archived mission: always resync.
      if (hasOpenTranscriptItems(list)) return false;
      if (staleAgainstMissionOnMount) return false;
      const lastUser = list.reduce((last, item, idx) => (item.kind === "user" && !item.queued ? idx : last), -1);
      if (lastUser < 0) return false;
      if (isSettledStatusOnMount) {
        return hasSettledTurnReply(list, { allowNonCompletedError: !isCompletedOnMount });
      }
      return true;
    })();
    const cleanStaleOnMount =
      !warmLiveOnMount &&
      !!readyOnMount?.stream.length &&
      hasSettledOutputOnMount &&
      !staleAgainstMissionOnMount &&
      readyOnMount?.cursor != null &&
      readyOnMount.cursor === readyOnMount.serverMaxSeq &&
      livePresentationSocket() &&
      !isMissionDirtyWhileUnfocused(id) &&
      !missionPhase(mission(), false).moving;
    // History must load even when the live connection has not opened yet,
    // unless the mission is already WarmLive or clean on an unbroken sync WS.
    let initialReady = true;
    streamHealthy = warmLiveOnMount;
    const justFetchedFromNetwork = hasFreshNetworkTranscript(id);
    const needsSettledReply =
      (isSettledStatusOnMount && !hasSettledOutputOnMount) || staleAgainstMissionOnMount;
    const needsDetailRefreshOnMount =
      Boolean(pendingMissionDetailRefresh(id)) || !mission() || (!warmLiveOnMount && !cleanStaleOnMount);
    const skipResyncOnMount =
      !needsSettledReply &&
      (warmLiveOnMount || cleanStaleOnMount || justFetchedFromNetwork) &&
      missingReplyCursor(readyOnMount?.stream ?? []) === undefined;
    if (skipResyncOnMount) {
      setActivityRead(true);
      if (needsDetailRefreshOnMount) void refresh();
      queueMicrotask(() => {
        if (!disposed && !hasPendingSearchTarget(p.id)) scrollIfPinned();
      });
    } else {
      // Let `/open` inside `resync(true)` populate `seedCachedMission` first so
      // `refresh()` consumes the seeded metadata with 0 extra `GET /missions/:id`
      // while still falling back to Core/localOrigins when `/open` did not seed it.
      const mountRefreshCount = refreshCount;
      void resync(true).then(() => {
        if (disposed) return;
        if (!hasPendingSearchTarget(p.id)) scrollIfPinned();
        if (needsDetailRefreshOnMount && refreshCount === mountRefreshCount) void refresh();
      });
    }
    let stopStream = () => {};
    const localSyncPending = createMemo(() => Boolean(mission()?.local_sync_pending));
    createEffect(() => {
      if (localSyncPending()) {
        streamHealthy = false;
        return;
      }
      const detach = attachMissionStream(p.id, {
        onEvent: (ev) => {
          if (ev.type === "mission_settings_updated") {
            const patch = extractMissionSettingsPatch(ev.data);
            setMission(old => (old ? { ...old, ...patch } : old));
            return;
          }
          if (ev.type === "mission_status_changed" || ev.type === "status") {
            if (ev.type === "mission_status_changed" && typeof ev.data.status === "string") {
              const version = statusVersion(ev.data);
              const admission = statusAdmission(untrack(mission) ?? {}, version);
              if (admission === "ignore") return;
              if (admission === "refresh") {
                void refresh(true);
                return;
              }
              const status = ev.data.status;
              statusSeen++;
              handledStreamStatus = mission()?.status !== status ? status : null;
              // Fold the final snapshot without advancing the history cursor over
              // a missing receipt. A refresh still fetches the authoritative events.
              if (["completed", "done", "awaiting_user", "waiting_user"].includes(status) &&
                  (ev.data.content || ev.data.summary)) {
                // Keep this fallback display-only. Replaying a status into the
                // live tail could close the next turn after a reconnect.
                setItems(current => applyStreamEvent(current, ev));
              }
              // A new turn started: the previous turn's ended job is history,
              // not a "Remote job stopped" failure, until the fresh read lands.
              setMission(old => ({ ...(old ?? {id:p.id,title:null,history:[],created_at:"",updated_at:""}),
                ...version,
                ...statusEventPatch(status, ev.data.reason, old?.remote_job, old?.execution),
                status_message: statusSummary(ev.data) ?? old?.status_message }));
              if (isArchived(status)) {
                const snap = mission();
                if (snap) {
                  window.dispatchEvent(new CustomEvent("orb:missions-archived-remotely", { detail: { missions: [{ ...snap, status }] } }));
                }
              }
              if (!missionPhase({ status } as Mission, false).moving && !isLiveStreamSettled(status)) {
                void resync(true);
              }
            }
            void refresh(true);
            return;
          }
          if (ev.type === "goal_status" || ev.type === "goal_iteration") {
            setLiveGoal(old => applyRemoteGoalEvent(old ?? { phase: "active", objective: "", iteration: 0 }, { type: ev.type, data: ev.data }));
          }
          if (ev.type === "secret_approval_decided" || ev.type === "mac_tether_decided" || ev.type === "privilege_approval_decided") {
            const reqId = typeof ev.data?.request_id === "string" ? ev.data.request_id : "";
            const prompt = typeof ev.data?.prompt === "string" ? ev.data.prompt : "";
            const autoResume = ev.data?.auto_resume === true && ev.data?.auto_resume_host === "client";
            if (autoResume && reqId && prompt && clientPlaced() && localBinding(p.id) && !handledSecretResumes.has(reqId)) {
              handledSecretResumes.add(reqId);
              void sendMsg(prompt);
            }
            return;
          }
          if (replaying && !readStalled()) held.push(ev);
          else applyLive(ev);
        },
        onLagged: () => { void refresh(true); void resync(true); },
        onReady: () => {
          streamHealthy = true;
          if (initialReady) {
            initialReady = false;
            if (!hasPendingSearchTarget(p.id)) scrollIfPinned();
            return;
          }
          void refresh(true);
          if (!isMissionWarmLive(p.id)) {
            void resync(true).then(() => { if (!hasPendingSearchTarget(p.id)) scrollIfPinned(); });
          }
        },
        onBatch: (evs) => {
          if (replaying && !readStalled()) held.push(...evs);
          else applyLiveBatch(evs);
        },
        onDisconnected: () => {
          initialReady = false;
          streamHealthy = false;
        },
      });
      stopStream = detach;
      onCleanup(() => {
        detach();
        if (stopStream === detach) stopStream = () => {};
      });
    });
    // Slow status poll — the stream is authoritative for content, but the
    // composer busy state shouldn't depend on it alone.
    let settledEmptyVerified = false;
    const stopPoll = pollWhileVisible(async () => {
      if (p.active === false) return;
      const wasMoving = missionPhase(mission(), activity()).moving;
      await refresh();
      const nowMoving = missionPhase(mission(), activity()).moving;
      if (nowMoving) settledEmptyVerified = false;
      // Reconcile through completion even if the live stream misses output.
      const transcript = items();
      const curMission = mission();
      const status = curMission?.status ?? "";
      const isCompletedStatus = status === "completed" || status === "done";
      // Partial text, thinking, tools, and pre-tool preambles are activity, not a final reply;
      // a prior interrupted turn's error row is not a final reply once completed.
      const hasFinalReply = hasSettledTurnReply(transcript, { allowNonCompletedError: !isCompletedStatus });
      const staleAgainstMission = isTranscriptBehindMission(peekReadyTranscript(p.id), curMission);
      const waitingForReply =
        staleAgainstMission ||
        (["awaiting_user", "waiting_user", "completed", "done"].includes(status) &&
          !hasFinalReply &&
          (viewItems().some(item => item.kind === "user" && !item.queued) || (!settledEmptyVerified && transcript.length === 0)));
      // When `streamHealthy` is true and the mission is still actively moving,
      // live events are already streaming over `/api/control/sync` — re-paging
      // 400 KB raw event batches every 10 s would saturate slow links.
      const stoppedMoving = wasMoving && !nowMoving;
      if (((wasMoving || nowMoving) && !streamHealthy) || stoppedMoving || waitingForReply) {
        if (transcript.length === 0 && !nowMoving) settledEmptyVerified = true;
        await resync(true);
      }
      // Transient load/queue failures recover automatically once Core is reachable again.
      if (error() || queueError() || syncStale()) await resync(true);
    }, 10000, "mission.status");
    onCleanup(() => {
      if (scroller && scroller.scrollHeight > 0) putTranscriptHeight(p.id, scroller.scrollHeight);
      stopStream();
      stopPoll();
    });
  }));

  const localMissionId=createMemo(()=>isClientPlacement(mission())?p.id:null);
  createEffect(() => {
    const id=localMissionId();
    if(!id)return;
    const reconcile = async () => {
      await import("../localAgents").then(m => m.refreshLocalBindings());
      if (localBinding(id)) await reconcileLocalRun(id);
    };
    const refreshLocal = () => reconcile().catch(console.error);
    void reconcile().then(async () => {
      const active = mission();
      if (active?.id === id && !localBinding(id)) {
        const { reconnectLocalFork } = await import("../localFork");
        await reconnectLocalFork(active);
        if (p.id === id && localBinding(id)) await reconcileLocalRun(id);
      }
    }).catch(console.error);
    let idleLocalSkips = 0;
    const stopPoll = pollWhileVisible(() => {
      if (!localRunActive(id)) {
        if (p.active === false || ++idleLocalSkips % 10 !== 0) return Promise.resolve();
      } else {
        idleLocalSkips = 0;
      }
      return reconcile();
    }, 2000, "mission.localReconcile");
    window.addEventListener('orb:queue-wake',refreshLocal);
    window.addEventListener('orb:refresh',refreshLocal);
    onCleanup(()=>{stopPoll();window.removeEventListener('orb:queue-wake',refreshLocal);window.removeEventListener('orb:refresh',refreshLocal);});
  });

  createEffect(() => {
    const transfer = mission()?.machine_transfer;
    if (transfer) void import("../machineTransfer").then(m => m.adoptTransferredWorkspace(transfer)).catch(e => setSendError(String(e)));
  });
  const clientPlaced = () => isClientPlacement(mission());
  createEffect(() => {
    const status = mission()?.status;
    if (!p.id || !clientPlaced() || !status || !localFailure(p.id) || localRunActive(p.id)) return;
    if (!isFailedStatus(status) && !queuedLocalMessages(p.id).some(row => !!row.result && ((row.result.exit_code != null && row.result.exit_code !== 0) || !!row.result.error))) {
      recordLocalFailure(p.id, null);
    }
  });
  const [sendingImmediate, setSendingImmediate] = createSignal(false);
  // One answer for the Stop button, the Working row and the sidebar (missionStatus.ts).
  const runState = createMemo(() => missionActivity(mission(), items(), { localRun: localRunActive(p.id), nodeName: nodeLabel }));
  // Send now: one continuous "Sending… → Working…" from the click to the new
  // turn, across the stop in between (missionStatus.ts `handoff`).
  const handoff = () => missionHandoff(p.id);
  const handoffTracker = createHandoffTracker();
  createEffect(() => {
    const current = handoff(), m = mission();
    if (!current) { handoffTracker.reset(); return; }
    if (handoffTracker.observe(current, m)) endHandoff(p.id, current.id);
  });
  onCleanup(() => { if (p.id) endHandoff(p.id); });
  const localQueueActive = () => clientPlaced() && queuedLocalMessages(p.id).some(row => !row.error && !row.interrupted && (row.state === "queued" || row.state === "dispatching" || row.state === "accepted"));
  const busy = () => {
    if(!p.id)return !p.launchError;
    if (sendingImmediate()) return true;
    if (localRunActive(p.id)) return true;
    if(clientPlaced()&&localRunKnown(p.id))return queuedLocalMessages(p.id).some(row=>row.state==='dispatching'&&!row.error);
    return runState().working;
  };

  /** Anything the agent has actually said or done in this turn. */
  const activity = () => {
    if (localRunActive(p.id) && localActivities(p.id).some(a => a.kind !== "status" && a.id !== "antigravity:status" && (a.kind !== "thinking" || !!a.detail?.trim()))) return true;
    const list = viewItems();
    const lastUser = list.reduce((last, item, index) => item.kind === "user" && !item.queued ? index : last, -1);
    return list.slice(lastUser + 1).some(i => (i.kind === "tool" || ((i.kind === "text" || i.kind === "think") && !!i.text.trim())));
  };
  /**
   * The mission is working and has produced nothing yet: the window where the
   * prompt animates instead of a banner. It stops the moment any output lands —
   * a tool call counts, not just text — and never runs for a state the user
   * has to act on, which keeps its own banner.
   */
  // Keep send continuity through the shared, bounded handoff lifecycle. An HTTP
  // receipt is only message identity, not liveness: if canonical transcript
  // events are missed, it can remain the tail long after the job/status settles.
  const awaitingTurn = () => runState().reason === "handoff";
  // A turn ended with messages still queued: Core delivers the next one in a
  // moment. Keep the Working row across that gap via deterministic `SM-24`
  // `orbFollowupQueueStep` reconciliation (clearing immediately when the new
  // turn starts, a failure lands, or all handover message IDs retire/cancel).
  const hasMissionFailure = () =>
    isFailedStatus(mission()?.status) || missionPhase(mission(), false).failed === true;
  const isTerminalMission = () => {
    const s = mission()?.status;
    return Boolean(s && isReopenable(s) && !isArchived(s) && !runState().working);
  };
  const [queueHandoverState, setQueueHandoverState] = createSignal<{ ids: string[]; postedAfterSeq: number } | null>(null);
  createEffect(on(busy, (now, before) => {
    if (now) { setQueueHandoverState(null); return; }
    if (!before || clientPlaced() || hasMissionFailure() || isTerminalMission()) return;
    const queuedTranscriptIds = items().flatMap(i => i.kind === "user" && i.queued && i.messageId ? [i.messageId] : []);
    const candidateIds = [...new Set([...remoteQueuedIds(), ...queuedTranscriptIds])];
    if (!candidateIds.length) return;
    setQueueHandoverState({ ids: candidateIds, postedAfterSeq: countDeliveredUserTurns() });
  }, { defer: true }));
  createEffect(() => {
    const handover = queueHandoverState();
    if (!handover) return;
    if (busy() || clientPlaced() || hasMissionFailure() || isTerminalMission()) {
      setQueueHandoverState(null);
      return;
    }
    const serverSet = new Set(remoteQueuedIds());
    const queuedTranscriptSet = new Set(items().flatMap(i => i.kind === "user" && i.queued && i.messageId ? [i.messageId] : []));
    const deliveredSet = new Set(deliveredRemote());
    const currentTurnSeq = countDeliveredUserTurns();
    const stillHandingOver = handover.ids.some(id => {
      const serverListed = serverSet.has(id) || queuedTranscriptSet.has(id);
      const step = stepFollowupPollReconcile({
        serverRev: 1,
        incomingServerRev: 1,
        clientMsgId: id,
        postedAfterSeq: handover.postedAfterSeq,
        turnSeq: currentTurnSeq,
        optimisticSending: false,
        serverListed,
        alreadyDelivered: deliveredSet.has(id),
      });
      // `serverListed` keeps the handover active while Core claims the queued
      // follow-up; once unlisted (cancelled or delivered) and not yet driving
      // `busy()`, retire the handover deterministically without a timer.
      return serverListed && !step.retiredNow && !deliveredSet.has(id);
    });
    if (!stillHandingOver) setQueueHandoverState(null);
  });
  const goalReason = createMemo(() => mission()?.terminal_reason ?? mission()?.execution?.terminal_reason);
  const remoteGoal = createMemo(() => {
    const m = mission();
    if (!m?.goal_mode || clientPlaced() || (m.placement_kind !== "remote" && !missionNode(m))) return;
    const hasPendingWork =
      (m.continuation?.count ?? 0) > 0 ||
      Boolean(m.continuation?.items?.length) ||
      (m.live_children_count ?? 0) > 0;
    const phase = remoteGoalPhase(m.status, goalReason(), hasPendingWork);
    const live = liveGoal();
    const replaced = Boolean(live?.objective && m.goal_objective && live.objective !== m.goal_objective);
    const objective = replaced ? live!.objective : (m.goal_objective ?? live?.objective ?? "");
    const iteration = replaced ? (live?.iteration ?? 0) : Math.max(m.goal_iteration ?? 0, live?.iteration ?? 0);
    if (m.status === "awaiting_wakeup" || m.status === "awaiting_user") return { phase, objective, iteration };
    return { phase: replaced ? (live?.phase ?? "active") : phase === "active" ? live?.phase ?? phase : phase, objective, iteration };
  });
  const goalRecovery = createMemo(() => {
    const m = mission();
    return !!remoteGoal() && ((m?.status === "interrupted" && goalReason() === "remote_goal_stopped") ||
      (m?.status === "awaiting_user" && goalReason() === "remote_goal_blocked") ||
      (m?.status === "failed" && (goalReason() === "remote_job_failed" || goalReason() === "remote_node_restarted")));
  });
  const [resumingGoal, setResumingGoal] = createSignal(false);
  async function resumeGoal() {
    const m = mission();
    if (!goalRecovery() || participant() || !m?.run_generation || resumingGoal()) return;
    setResumingGoal(true);
    try {
      await resumeRemoteGoal(m.id, m.run_generation);
      await refresh();
    } catch (e) {
      if (String(e).includes("resume_conflict")) await refresh();
      else setSendError(launchError(e));
    } finally {
      setResumingGoal(false);
    }
  }
  const working = () => {
    if(sendError())return false;
    if(!p.id)return !p.launchError;
    // A terminal mission shows no pending turn unless this client is sending.
    const ownSend = Boolean(handoff()) || sendingImmediate() || localRunActive(p.id) || optimisticList().some(item => !item.waiting && !item.failed) || localQueueActive();
    if(!pendingTurnAllowed(mission()?.status, { sendInFlight: ownSend }))return false;
    if(queueHandoverState())return true;
    if(sendingImmediate()&&!handoff())return false;
    if(clientPlaced() && !localRunActive(p.id) && (localFailure(p.id) || queuedLocalMessages(p.id).some(row=>row.interrupted)))return false;
    return busy() || optimisticList().some(item => !item.waiting && !item.failed) || queuedLocalMessages(p.id).some(row=>!row.error && (!row.waiting || row.state==='dispatching' || row.state==='accepted'));
  };
  // A terminal snapshot newer than an unacknowledged send: the message is not
  // sent (Retry keeps its id), unless it was delivered after it was posted.
  // A row Core still lists in GET /api/control/queue is real and owned by the
  // queue: never mark it not_sent or discard while its id is in the list.
  createEffect(() => {
    const m = mission();
    if (!m || clientPlaced() || !isTerminalMission()) return;
    const listedIds = new Set(remoteQueuedIds());
    const terminalAt = Date.parse(m.updated_at ?? "");
    const delivered = items().flatMap(i => i.kind === "user" && !i.queued
      ? [{ id: i.messageId, content: i.text, at: terminalAt }] : []);
    let unsent = false;
    for (const draft of untrack(optimisticList)) {
      if (draft.failed) continue;
      const fate = followupAfterTerminal({ id: draft.id, content: draft.text, postedAt: draft.postedAt, acknowledged: listedIds.has(draft.id) }, terminalAt, delivered);
      if (fate === "discard") drafts.remove(draft.id);
      else if (fate === "not_sent") { drafts.setFailed(draft.id, true); endHandoff(m.id, draft.id); unsent = true; }
    }
    if (unsent) untrack(() => { if (!sendError()) setSendError("Not sent: the mission ended before Core accepted this message. Retry sends it again."); });
  });
  // Unified execution-derived phase label (`missionStatus.ts`): starting/transferred
  // missions say "Starting <Harness>" until execution or first output is confirmed.
  const transferStarting = () => Boolean(p.id && transferAccess()?.transferForDestination(p.id)?.stage === "destination_starting");
  createEffect(() => {
    transferAccess()?.observeTransferDestination(mission(), items(), Boolean(p.id && (transcriptVersion(), peekTranscript(p.id)?.activity)));
  });
  const phaseLabel = () => executionPhaseLabel(mission(), {
    activity: activity(),
    handoff: Boolean(handoff()),
    stopping: sendingImmediate(),
    transferStarting: transferStarting(),
    remoteLaunch: !clientPlaced() && Boolean(missionNode(mission()) || (receipt?.nodeId && !["core", "local"].includes(receipt.nodeId)))
      && (mission()?.run_generation ?? 1) <= 1 && countDeliveredUserTurns() <= 1
      && !(p.id && peekReadyTranscript(p.id)?.hasOlder),
  });
  const openOriginalSource = createMemo(() => {
    if (goalReason() === "remote_node_restarted") return undefined;
    const sourceId = forkSource(mission() ?? {});
    if (!sourceId) return undefined;
    return () => window.dispatchEvent(new CustomEvent("orb:open-page", { detail: `m:${sourceId}` }));
  });

  // Only the draft that owns the visible retry action can share a bubble.
  const overlappingDraft = createMemo(() => {
    const row = failedDraft();
    if (!row || sendError()) return;
    const text = activeDeliveredText(items(), isRunning(mission()?.status));
    return overlapsDeliveredTurn(row, text) ? row : undefined;
  });
  const viewItems = createMemo(() => {
    const ready = p.id ? peekReadyTranscript(p.id) : undefined;
    const spinePending = Boolean(ready?.hasOlder && ready.spineComplete === false);
    const record = mission();
    const rawItems = items();
    const history = stripGoalCompletionMarkers(rawItems);
    const canonical = withInitialPrompt(history, record, receipt, awaiting() || spinePending);
    const outbox = [...acceptedLocalMessages(p.id), ...queuedLocalMessages(p.id).filter(row=>!row.error&&(!row.waiting||row.state==='accepted'||row.state==='dispatching'))];
    const drafts=optimisticList();
    const projected: StreamItem[] = [];
    if (outbox.length || drafts.length) {
      const known = new Set<string | undefined>();
      for (const i of canonical) if (i.kind === "user") known.add(i.messageId);
      for (const row of outbox) {
        if (known.has(row.id)) continue;
        known.add(row.id);
        projected.push({kind:'user',key:`user:client:${row.id}`,messageId:row.id,text:row.text});
      }
      for (const draft of drafts) {
        if (draft === overlappingDraft()) continue;
        if ((draft.waiting && !draft.failed && !sendError()) || known.has(draft.id)) continue;
        known.add(draft.id);
        projected.push({kind:'user',key:`user:client:${draft.id}`,messageId:draft.id,text:draft.text,images:draft.images});
      }
    }
    return mergeProjectedViewItems({
      canonical,
      projected,
      nativeTools: clientPlaced() ? localActivitiesToStreamItems(localActivities(p.id)) : [],
      live: localLiveText(p.id),
      liveKey: `local:${p.id}`,
      runActive: localRunActive(p.id),
      busy: busy(),
    });
  });

  /** A running turn that shows no activity: still reading it, or the read stalled or failed. */
  const missingActivity = createMemo<"loading" | "stalled" | null>(() => {
    if (!p.id || clientPlaced() || !working()) return null;
    const last = items().filter(item => item.kind !== "user" || !item.queued).at(-1);
    if (last && last.kind !== "user") return null;
    if (readStalled() || syncStale()) return "stalled";
    // A turn just launched here has nothing to load yet: its own label says what it waits for.
    return !receipt && !activityRead() && (awaiting() || syncing()) ? "loading" : null;
  });

  const nonQueuedViewItems = createMemo(() => {
    const list = viewItems();
    let filtered = list;
    for (let i = 0; i < list.length; i++) {
      if (list[i].kind === "user" && (list[i] as Extract<StreamItem, { kind: "user" }>).queued) {
        filtered = list.filter((it) => it.kind !== "user" || !it.queued);
        break;
      }
    }
    const status = mission()?.status?.toLowerCase() ?? "";
    if (status && !working() && !missionPhase(mission(), false).moving && isTerminalOrStoppedStatus(status)) {
      return settleTranscriptForStoppedMission(filtered);
    }
    return filtered;
  });
  const confirmedRemote = createMemo<Array<{id:string;content:string;attached?:boolean}>>(
    () => clientPlaced() ? [] : items().flatMap((item) => item.kind === "user" && item.queued === true && !!item.messageId ? [{ id: item.messageId, content: item.text, attached: item.attached }] : []),
    [],
    { equals: (a, b) => a.length === b.length && a.every((v, i) => v.id === b[i].id && v.content === b[i].content && v.attached === b[i].attached) },
  );
  const deliveredRemote = createMemo<string[]>(
    () => items().flatMap((item) => item.kind === "user" && !item.queued && item.messageId ? [item.messageId] : []),
    [],
    { equals: (a, b) => a.length === b.length && a.every((v, i) => v === b[i]) },
  );
  // User bubbles already visible in the active/trailing turn of the transcript
  // (after the last assistant text). Passed to `<QueuedMessages>` so an already-
  // dispatched local message is never shown simultaneously in the transcript and
  // in the `Sending…` queue drawer.
  const activeTranscriptUserIds = createMemo<string[]>(
    () => nonQueuedViewItems().flatMap((item) => item.kind === "user" && item.messageId ? [item.messageId] : []),
    [],
    { equals: (a, b) => a.length === b.length && a.every((v, i) => v === b[i]) },
  );
  const activeTranscriptUserTexts = createMemo<string[]>(() => {
    const list = nonQueuedViewItems();
    const out: string[] = [];
    for (let i = list.length - 1; i >= 0; i--) {
      const item = list[i];
      if (item.kind === "text" && !item.live && item.text.trim()) break;
      if (item.kind === "user") out.push(item.text);
    }
    return out;
  }, [], { equals: (a, b) => a.length === b.length && a.every((v, i) => v === b[i]) });
  const visibleViewItems = createMemo(() => visibleTranscript(viewItems(), isFleetNodeOnline));
  // An old failed turn must neither open sign-in actions nor suppress a new failure.
  const latestTurnError = createMemo(() => {
    const rows = visibleViewItems();
    for (let i = rows.length - 1; i >= 0; i--) {
      const row = rows[i];
      if (row.kind === "error") return row.key;
      if (row.kind === "user" && !row.queued) break;
    }
  });
  const planProgress = createPlanProgress({get mission(){return p.id;},get items(){return viewItems();},get active(){return clientPlaced()?localRunActive(p.id):busy();}});
  createEffect(() => { if (p.active !== false) p.onPlan?.(p.id, planProgress()); });
  const contextMetric = createMemo(() => { transcriptVersion(); return peekTranscript(p.id)?.context; });
  const estimatedTokens = createMemo<number>(previous =>
    contextMetric()?.used_tokens ?? Math.max(previous, estimateTokens(items())), 0);
  const titleContext = createMemo(() => awaiting() && !items().length ? null :
    contextPct(estimatedTokens(), contextMetric()?.limit_tokens ?? contextWindow(mission()?.backend)));
  createEffect(() => { if (p.active !== false) p.onContext?.(p.id, titleContext()); });
  createEffect(on(isSlotActive, (isActive, wasActive) => {
    if (!isActive || wasActive !== false) return;
    queueMicrotask(() => {
      if (disposed || p.active === false) return;
      scroller?.dispatchEvent(new Event("orb:slot-shown"));
      pin.restoreVisible();
    });
    if (p.id && isMissionDirtyWhileUnfocused(p.id)) {
      void refresh();
      void resync(true);
    }
  }, { defer: true }));
  let fulfillingTargetId = 0;
  createEffect(() => {
    const target = pendingSearchTarget();
    if (!target || target.missionId !== p.id || awaiting() || syncing() || fulfillingTargetId === target.requestId) return;
    fulfillingTargetId = target.requestId;
    void fulfillSearchTarget({
      missionId: p.id,
      target,
      getItems: () => viewItems().filter(i => i.kind !== "user" || !i.queued),
      onHydrated: next => setItems(reuseUnchanged(items(), next)),
      getScroller: () => scroller,
      beginJump: pin.beginJump,
      endJump: pin.endJump,
    });
  });

  const goalUnavailable = () => {
    const m = mission();
    const node = missionAssignedNode(m);
    if (!clientPlaced() && ((node && node !== "local" && node !== "core") || /^(remote(?:_node)?|managed[_-].+)$/.test(m?.placement_kind ?? ""))) {
      const backend = m?.backend;
      const supported = p.remoteLaunchCapability !== undefined
        ? remoteGoalSupport(p.remoteLaunchCapability, backend)
        : Boolean(backend && GOAL_HARNESSES.has(backend));
      return supported ? undefined : REMOTE_GOAL_UNSUPPORTED;
    }
  };
  const sendMsgOnce = async (text: string, images: DraftImage[], chips: AttachChip[], attemptId: ReturnType<typeof crypto.randomUUID>, replace: LocalQueueEdit | false = false) => {
    const targetMissionId = boundMissionId || p.id;
    if (!targetMissionId || staleMission()) return false;
    const version = connectionVersion();
    const optEntry = drafts.find(attemptId);
    if (replace && (!replace.current() || !clientPlaced())) return false;
    if (optEntry?.journal && clientPlaced()) {
      setSendError("This unconfirmed remote send cannot be retried on a local mission.");
      return false;
    }
    const pendingSettings = inflightSettings.get(targetMissionId);
    if (pendingSettings) await pendingSettings;
    if (staleMission() || p.id !== targetMissionId || connectionVersion() !== version) return false;
    if (optEntry && !drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
    if (replace && !clientPlaced()) return false;
    setSendError(null);
    if (clientPlaced()) {
      const sendVersion=connectionVersion(),sendMission=targetMissionId;
      const active = mission();
      if (!active || active.id !== sendMission) {
        setSendError("The conversation is still loading. Your draft is kept.");
        return false;
      }
      const { localBindingError } = await import("../localFork");
      const bindingError = await localBindingError(active);
      if (p.id !== sendMission || connectionVersion() !== sendVersion) return false;
      if (bindingError) {
        setSendError(bindingError);
        return false;
      }
      try {
        const { prepareLocalFollowup } = await import("../localFollowup");
        const current = mission();
        if (current?.id !== sendMission) throw new Error("Conversation changed. Your draft is kept.");
        const { binding, model, sent, imagePaths, seed } = await prepareLocalFollowup(current, text, chips, images);
        if(connectionVersion()!==sendVersion||staleMission()||p.id!==sendMission)throw new Error("Conversation changed. Your draft is kept.");
        if (optEntry && !drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
        await enqueueLocalMessage({id:sendMission,harness:binding.harness,bin:binding.bin,cwd:binding.cwd,prompt:sent,model,effort:normalizeEffort(current.model_effort,binding.harness) ?? undefined,service_tier:binding.harness === "codex" ? missionSpeed(current) : undefined,imagePaths},imagePrompt(text,imagePaths,images),{id:attemptId,replace,waiting:optEntry?.waiting ?? busy()});
        if (seed) seedDelivered(sendMission);
        drafts.remove(attemptId);
        if (chips === followAttach()) setFollowAttach([]);
        return true;
      } catch (e) {
        // Launch rejection belongs to the composer; it is not a second mission failure.
        recordLocalFailure(sendMission, null);
        setSendError(e instanceof Error ? e.message : String(e));
        return false;
      }
    }
    const attachments = chips.map(chipToAttachment);
    try {
      const sent = optEntry?.staged ?? imagePrompt(text, await stageRemoteImages(images, mission()), images);
      if (staleMission() || p.id !== targetMissionId) throw new Error("Conversation changed. Your draft is kept.");
      if (version !== connectionVersion()) throw new Error("Connection changed. Your draft is kept.");
      if (optEntry && !drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
      const scope = optEntry && !replace ? remoteSendScope(targetMissionId) : undefined;
      if (optEntry && !replace) {
        if (!scope || (optEntry.journal && optEntry.journal !== scope)) throw new Error("Wait for the original account before sending.");
        const reserved = await reserveRemoteSend(scope, { id: attemptId, text, staged: sent, chips }, !!optEntry.journal);
        if (!reserved) {
          drafts.remove(attemptId);
          return false;
        }
        if (!drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
        if (await optEntry.stored?.() === false) {
          // No dispatch was possible. The old composer retained its own backup.
          await retireRemoteSend(scope, attemptId, null);
          return false;
        }
        if (!drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
        drafts.upsert({ ...optEntry, attached: !!chips.length, staged: sent, journal: scope, stored: undefined });
        if (staleMission() || p.id !== targetMissionId || version !== connectionVersion() ||
            scope !== remoteSendScope(targetMissionId)) return false;
        if (!drafts.has(attemptId)) return activeSends.get(attemptId)?.confirmed === true;
      }
      const result = await sendMissionMessage(targetMissionId, sent, attachments, attemptId, mission(), setCoreRestarting);
      if (scope) await retireRemoteSend(scope, attemptId, result.id).catch(swallow("mission.confirmReceipt"));
      if (staleMission()) return true;
      if (result.replacement) {
        endHandoff(targetMissionId, attemptId);
        endHandoff(targetMissionId, result.id);
        const replacement = result.replacement;
        const nodeId = missionNode(replacement) ?? missionNode(mission()) ?? "";
        rememberLaunch(replacement.id, { prompt: sent, nodeId, destination: nodeLabel(nodeId), replacement: true });
        drafts.remove(attemptId);
        if (chips === followAttach()) setFollowAttach([]);
        // Core archived this mission as superseded by the replacement: it
        // leaves every list in the same batch the replacement joins them, so
        // the sidebar never shows the conversation twice.
        batch(() => {
          window.dispatchEvent(new CustomEvent("orb:mission-archived", { detail: { id: targetMissionId } }));
          p.onFork?.(replacement);
        });
        return true;
      }
      if (result.queued) {
        endHandoff(targetMissionId, attemptId);
        endHandoff(targetMissionId, result.id);
      }
      const event: StreamEvent = { type: "user_message", eventId: result.id, data: { id: result.id, content: sent, queued: result.queued, receipt: true, attached: chips.length > 0 } };
      if (replaying) held.push(event);
      else {
        applyLive(event);
        drafts.remove(attemptId);
      }
      if (chips === followAttach()) setFollowAttach([]);
      void refresh();
      return true;
    }
    catch (e) {
      endHandoff(targetMissionId, attemptId);
      // A keyed echo or queue receipt may have arrived while HTTP was pending.
      if (activeSends.get(attemptId)?.confirmed) return true;
      log.warn("mission.send", errorText(e), { mission: targetMissionId, message: attemptId });
      if (isLocalBusyRefusal(e)) {
        const scope = drafts.find(attemptId)?.journal;
        if (scope) await retireRemoteSend(scope, attemptId, null).catch(swallow("mission.busyRefusal"));
        // Core refused this local turn with a replayable 409/503 busy refusal
        // (`message_accepted: false, queued: false`). Drop the optimistic entry so it
        // never lingers as a ghost accepted turn, and let Composer restore the draft
        // so a subsequent send gets a fresh client_message_id.
        drafts.remove(attemptId);
      }
      if (!staleMission()) setSendError(launchError(e));
      return false;
    }
  };
  // A follow-up sent to a stopped mission: hide the stop notice until Core
  // reports a change (its updated_at moves), then normal failure display resumes.
  const [sentOverStop, setSentOverStop] = createSignal<string | null>(null);
  // A rejected send changed nothing: show the stop notice again.
  createEffect(() => { if (sendError()) setSentOverStop(null); });
  // Once the follow-up is queued, the queue itself keeps the notice hidden; when
  // that queue empties again (sent or cancelled) the suppression is no longer needed.
  let sawQueued = false;
  createEffect(() => {
    if (!sentOverStop()) { sawQueued = false; return; }
    const queued = localQueueActive() || remoteQueuedIds().length > 0 || items().some(i => i.kind === "user" && i.queued);
    if (queued) sawQueued = true;
    else if (sawQueued) setSentOverStop(null);
  });
  // Any status or update after the follow-up ends the suppression for good,
  // so a failure reported later (stream or poll) shows normally.
  createEffect(() => {
    const m = mission();
    const snap = sentOverStop();
    if (snap && m && `${m.status}|${m.updated_at}` !== snap) setSentOverStop(null);
  });
  const sendMsg = (text: string, images: DraftImage[] = [], chips: AttachChip[] = followAttach(), explicitId?: ReturnType<typeof crypto.randomUUID>, replace: LocalQueueEdit | false = false) => {
    setSentOverStop(mission() ? `${mission()!.status}|${mission()!.updated_at}` : null);
    if (!replace && working()) usageTelemetry.action("queue", "composer");
    const attemptId = explicitId ?? crypto.randomUUID();
    const draft = drafts.find(attemptId);
    const version = connectionVersion();
    const attempt = { confirmed: false };
    activeSends.set(attemptId, attempt);
    if (draft) {
      drafts.upsert({ ...draft, retry: () => {
        const current = drafts.find(attemptId);
        if (!current?.failed || staleMission()) return;
        if (current.journal ? current.journal !== remoteSendScope(p.id) : version !== connectionVersion()) return;
        drafts.setFailed(attemptId, false);
        void sendMsg(text, images, chips, attemptId, replace);
      } });
    }
    if (p.id && !clientPlaced() && !replace && !busy() && !drafts.inFlightOtherThan(attemptId)) {
      beginHandoff(p.id, attemptId);
    }
    const run = sendChain.then(async () => {
      if (version !== connectionVersion()) {
        if (draft?.journal && draft.journal === remoteSendScope(p.id)) drafts.setFailed(attemptId, true);
        else drafts.remove(attemptId);
        if (p.id) endHandoff(p.id, attemptId);
        return false;
      }
      if (attempt.confirmed || (draft && !drafts.has(attemptId))) return attempt.confirmed;
      drafts.setFailed(attemptId, false);
      const accepted = await sendMsgOnce(text, images, chips, attemptId, replace);
      if (!accepted) {
        if (p.id) endHandoff(p.id, attemptId);
        if (version !== connectionVersion() && drafts.find(attemptId)?.journal !== remoteSendScope(p.id)) drafts.remove(attemptId);
        else if (drafts.has(attemptId)) drafts.setFailed(attemptId, true);
      }
      return accepted;
    }).finally(() => {
      if (activeSends.get(attemptId) === attempt) activeSends.delete(attemptId);
    });
    sendChain = run.then(() => undefined, () => undefined);
    return run;
  };

  // Reloads cannot distinguish a lost receipt from a request that never
  // left this machine. Restore retry controls, never automatically post.
  const [unresolved, setUnresolved] = createSignal<RemoteSend[]>([]);
  const [claims, setClaims] = createSignal<string[]>();
  const unresolvedTransfer = () => claims() && unresolved().find(row => row.sourceId && !remoteQueuedIds().includes(row.sourceId));
  const [recoveryTick, reloadTransfers] = createSignal(0);
  createEffect(on([createMemo(() => remoteSendScope(p.id)), recoveryTick], ([scope]) => {
    drafts.retain(row => !row.journal || row.journal === scope);
    setUnresolved([]);
    if (!scope) return;
    onCleanup(observeQueueSettlement(scope, id => {
      if (id) drafts.retain(row => row.journal !== scope || row.id !== id || !row.failed);
      reloadTransfers(n => n + 1);
    }));
    let live = true;
    onCleanup(() => { live = false; });
    void recoverRemoteSends(scope).then(rows => {
      if (!live || staleMission() || scope !== remoteSendScope(p.id)) return;
      setUnresolved(rows.filter(row => row.awaitingRemoval));
      for (const row of rows) {
        if (row.awaitingRemoval || drafts.has(row.id)) continue;
        drafts.upsert({ id: row.id, text: row.text, attached: !!row.chips.length, staged: row.staged, images: [], waiting: false,
          postedAt: 0, journal: scope, failed: true, retry: () => {
            if (staleMission() || scope !== remoteSendScope(p.id) || !drafts.find(row.id)?.failed) return;
            drafts.setFailed(row.id, false);
            void sendMsg(row.text, [], row.chips, row.id);
          } });
      }
    }).catch(swallow("mission.recoverSends"));
  }));
  createEffect(() => {
    // Absence from the queue cannot prove what happened to a lost DELETE.
    // The optimistic Send now injection also carries a local receipt.
    const claimed = claims() ?? [];
    const scope = remoteSendScope(p.id);
    if (!scope) return;
    for (const { sourceId, id } of unresolved()) {
      if (sourceId && (claimed.includes(sourceId) || items().some(item =>
        item.kind === "user" && !item.queued && !item.receipt && item.messageId === sourceId))) {
        void retireQueueTransferBySource(scope, sourceId, id).catch(swallow("mission.retireQueueTransfer"));
      }
    }
  });
  const discardFailed = async (id: string) => {
    const row = drafts.find(id);
    if (!row?.failed) return;
    if (row.journal) await retireRemoteSend(row.journal, row.id, null);
    drafts.remove(row.id);
    setSendError(null);
  };

  const [resend, setResend] = createSignal<{id:ReturnType<typeof crypto.randomUUID>;text:string;waiting:boolean;state:"sending"|"accepted"|"error";error?:string}>();
  const resendKnown = () => !!resend() && (items().some(i=>i.kind==='user'&&i.messageId===resend()!.id)||queuedLocalMessages(p.id).some(row=>row.id===resend()!.id));
  const deliverResend = async () => {
    const row=resend();if(!row||row.state==='sending')return;
    setResend({...row,state:"sending",error:undefined});
    const version=connectionVersion();
    try {
      const project=mission()?.project;
      const chips=project?mentionedChips(row.text,await loadAttachItems(project)):[];
      if(version!==connectionVersion()||staleMission())return;
      const accepted=await sendMsg(row.text,[],chips,row.id);
      if(version!==connectionVersion()||staleMission())return;
      setResend({...row,state:accepted?"accepted":"error",error:accepted?undefined:sendError()||"Couldn’t send. Retry uses the same message identity."});
      if(!accepted)setSendError(null);
    } catch(error) {
      if(version===connectionVersion()&&!staleMission())setResend({...row,state:"error",error:String(error)});
    }
  };
  const sendEditedPrompt = (text: string, messageId?: string) => {
    usageTelemetry.action("message_edit", "transcript");
    // A stored message is replaced, like Cursor: a new version of the
    // conversation keeps the history before it and continues with the new
    // text. The old version is stopped, not archived: it stays listed as an
    // earlier version of the conversation, so nothing jumps to the archive.
    const source = mission();
    if (messageId && p.id && source?.backend && p.onFork) return replaceFrom(source, messageId, text);
    // One pending resend owns its identity even across ambiguous network failures.
    if(resend()?.state==='sending')return true;
    if(resend()?.state==='error'&&!resendKnown())return false;
    setResend({id:crypto.randomUUID(),text,waiting:busy(),state:"accepted"});
    pin.pin();
    void deliverResend();
    return true;
  };

  const replaceFrom = async (source: Mission, messageId: string, text: string) => {
    try {
      const [{ forkEditedMessage }, { stopSource }] = await Promise.all([import("../localFork"), import("../forkTransfer")]);
      const next = await forkEditedMessage(source, messageId, text);
      p.onFork?.(next);
      void stopSource(source.id).catch(() => undefined);
      return true;
    } catch (e) {
      setSendError(e instanceof Error ? e.message : String(e));
      return false;
    }
  };

  const stopM = () => {
    const targetMissionId = boundMissionId || p.id;
    if (!targetMissionId) return;
    if (clientPlaced()) {
      void stopLocal(targetMissionId).then(() => flushClientLink(targetMissionId)).then(() => setClientMissionStatus(targetMissionId, "interrupted")).then(() => refresh()).catch(e => setSendError(String(e)));
      return;
    }
    void cancelMission(targetMissionId).then(() => refresh()).catch(e => setSendError(launchError(e)));
  };

  const [recoveryPending, setRecoveryPending] = createSignal(false);
  const actOnRecovery = async (action: "resume" | "cancel") => {
    const targetMissionId = boundMissionId || p.id;
    if (!targetMissionId || recoveryPending()) return;
    setRecoveryPending(true);
    try {
      if (action === "resume") await resume();
      else { await cancelMission(targetMissionId); await refresh(); }
    } catch (error) { setSendError(launchError(error)); }
    finally { setRecoveryPending(false); }
  };

  const [forceSlotPending, setForceSlotPending] = createSignal(false);
  const forceStartSlot = async () => {
    const targetMissionId = boundMissionId || p.id;
    if (!targetMissionId || forceSlotPending()) return;
    setForceSlotPending(true);
    try {
      const updated = await forceMissionSlot(targetMissionId);
      if (!staleMission()) {
        statusSeen++;
        setMission(updated);
      }
    } catch (error) {
      if (!staleMission()) {
        notify({ kind: "error", key: `force-slot:${targetMissionId}`, title: "Couldn’t run immediately", message: launchError(error) });
      }
    } finally {
      setForceSlotPending(false);
    }
  };
  const forceSlotHandler = () => canForceSlot(mission()) ? () => void forceStartSlot() : undefined;

  const prepareImmediate = async (row: { id: string; content: string; attached?: boolean }) => {
    const scope = remoteSendScope(p.id);
    if (!scope || staleMission()) throw new Error("Wait for the original account before sending.");
    const project = mission()?.project;
    const chips = project && row.content.includes("@") ? mentionedChips(row.content, await loadAttachItems(project)) : [];
    if (row.attached && !chips.length) throw new Error("Cannot reconstruct the attached context. The message stays queued.");
    if (scope !== remoteSendScope(p.id)) throw new Error("Conversation changed.");
    const { release, retire } = await prepareQueueTransfer(scope, row.id, row.content, chips);
    return { retire, release: async () => {
      const transfer = await release();
      return { ...row, id: transfer.id };
    } };
  };
  const sendRemoteImmediate = async (
    ordered: { id: string; content: string; attached?: boolean }[],
    liveInjected?: { id: string; content: string; attached?: boolean }[],
  ) => {
    const targetMissionId = boundMissionId || p.id;
    if (!targetMissionId || staleMission()) return;
    if (liveInjected?.length) {
      beginHandoff(targetMissionId, liveInjected[0].id, Date.now(), true);
      for (const row of liveInjected) {
        const presented = messagePresentation(row.content);
        const event: StreamEvent = {
          type: "user_message",
          eventId: row.id,
          data: {
            id: row.id,
            content: presented.text,
            queued: false,
            receipt: true,
            attached: Boolean(row.attached || presented.attached),
          },
        };
        // Shown now even while a history replay is in flight: the replay
        // re-applies live events after its snapshot, so this is not lost, and
        // the queue row it replaces is leaving in this same batch.
        applyLive(event);
      }
    }
    if (!ordered.length) return;
    const scope = remoteSendScope(targetMissionId);
    if (!scope) throw new Error("Wait for the original account before sending.");
    const version = connectionVersion();
    const stale = () => staleMission() || p.id !== targetMissionId || version !== connectionVersion() || scope !== remoteSendScope(targetMissionId);
    const prepared = new Map((await recoverRemoteSends(scope)).map(row => [row.id as string, row]));
    if (stale()) return;
    if (ordered.some(row => !prepared.get(row.id)?.sourceId || prepared.get(row.id)?.awaitingRemoval)) {
      throw new Error("Queue transfer no longer pending.");
    }
    const wasBusy = busy();
    beginHandoff(targetMissionId, ordered[0].id, Date.now(), true);
    setSendingImmediate(true);
    setSendError(null);
    // Show the messages as sent right away: stopping a remote turn can take
    // several seconds, and the queue row has already disappeared.
    const projected = ordered.map(row => row.id as ReturnType<typeof crypto.randomUUID>);
    drafts.replaceAll(ordered.map(({ id }) => {
      const row = prepared.get(id)!;
      return { id: row.id, text: row.text, attached: !!row.chips.length, staged: row.staged, journal: scope, images: [], waiting: false,
        postedAt: Date.parse(mission()?.updated_at ?? ""), retry: () => {
          if (!drafts.find(id)?.failed || staleMission() || scope !== remoteSendScope(p.id)) return;
          drafts.setFailed(id, false);
          void sendMsg(row.text, [], row.chips, row.id);
        } };
    }));
    pin.pin();
    try {
      if (wasBusy) {
        await cancelMission(targetMissionId).catch(swallow("mission.sendNow.cancel", { mission: targetMissionId }));
        for (let poll = 0; poll < 75; poll++) {
          if (stale()) return;
          try {
            const current = await getMission(targetMissionId, { includeHistory: false });
            if (stale()) return;
            setMission(current);
            const stillStopping =
              isRunning(current.status) ||
              current.execution?.state === "stopping" ||
              (!!current.remote_job && current.remote_job.phase !== "finished");
            if (!stillStopping) break;
          } catch {
            break;
          }
          await new Promise(r => setTimeout(r, 200));
        }
      }
      if (stale()) return;
      const outcome = await deliverInOrder({
        mission: targetMissionId,
        rows: ordered.map(row => ({ ...row, dispatchId: row.id })),
        attempts: wasBusy ? 30 : 1,
        send: async (target, _text, _attachments, id) => {
          const row = prepared.get(id)!;
          const destination = remoteSendScope(target);
          if (!destination || stale()) throw new Error("Conversation changed.");
          if (!await reserveRemoteSend(destination, row, true)) throw new Error("Transfer no longer pending.");
          if (stale()) throw new Error("Conversation changed.");
          const result = await sendMissionMessage(target, row.staged, row.chips.map(chipToAttachment), row.id);
          await retireRemoteSend(destination, row.id, result.id).catch(swallow("mission.confirmTransfer"));
          if (result.replacement) {
            const next = remoteSendScope(result.replacement.id);
            if (!next || stale()) throw new Error("Conversation changed.");
            for (const remaining of ordered.slice(ordered.findIndex(item => item.id === id) + 1)) {
              const intent = prepared.get(remaining.id)!;
              await reserveRemoteSend(next, intent, false);
              await retireRemoteSend(destination, intent.id, null);
            }
          }
          return result;
        },
        attachments: () => [],
        stale,
        onReplacement: (replacement, text) => {
          const nodeId = missionNode(replacement) ?? missionNode(mission()) ?? "";
          rememberLaunch(replacement.id, { prompt: text, nodeId, destination: nodeLabel(nodeId), replacement: true });
        },
        onDelivered: (row, result, text, attachments) => {
          // Queued behind a turn that is still stopping is accepted delivery:
          // Core sends it next. Deleting and resending would risk losing it.
          drafts.remove(row.id);
          const event: StreamEvent = { type: "user_message", eventId: result.id, data: { id: result.id, content: text, queued: result.queued, receipt: true, attached: Boolean(row.attached || messagePresentation(row.content).attached || attachments.length > 0) } };
          if (replaying) held.push(event);
          else applyLive(event);
        },
      });
      if (outcome.kind === "stale") return;
      if (outcome.kind === "replaced") {
        if (outcome.forwardError) {
          log.warn("mission.forwardToReplacement", errorText(outcome.forwardError), { replacement: outcome.replacement.id, undelivered: outcome.undelivered.length });
          const count = outcome.undelivered.length;
          notify({ kind: "error", key: `forward:${outcome.replacement.id}`, title: `Couldn’t send ${count} queued message${count === 1 ? "" : "s"} to the new conversation`, message: "Check the new conversation before resending missing messages." });
        }
        p.onFork?.(outcome.replacement);
        return;
      }
      if (!staleMission()) await refresh();
    } catch (e) {
      if (!staleMission()) setSendError(launchError(e));
      // Keep what was not delivered visible as failed rather than losing it.
      drafts.setFailed(projected, true);
      throw e;
    } finally {
      setSendingImmediate(false);
      if (stale()) endHandoff(targetMissionId, ordered[0].id);
      { const sent = new Set<string>(projected); drafts.retain(item => !sent.has(item.id) || !!item.failed); }
    }
  };

  const hasChapters = createMemo(() => {
    let count = 0;
    for (const item of viewItems()) {
      if (item.kind === "user" && !item.queued && item.text.trim()) {
        if (++count >= 4) return true;
      }
    }
    return false;
  });
  const showTurnRecap = createMemo(() => {
    const m = mission();
    if (!m || busy() || isWorking(m.status)) return false;
    return viewItems().some(item => item.kind === "user" && !item.queued);
  });

  return (
    <>
      {/* Centred in the title-bar row, just left of its icons (Codex / ChatGPT desktop). */}
      <Show when={p.active !== false && hasChapters() && document.getElementById("tb-tools")}>{slot => <Portal mount={slot()}>
        <div class="mission-tools"><Suspense><Chapters items={viewItems()} scroller={() => scroller} /></Suspense></div>
      </Portal>}</Show>
      <div
        class="scroll"
        ref={el => { scroller = el; pin.ref(el); }}
        onScroll={pin.onScroll}
      >
        <div class="col" style={peekTranscriptHeight(p.id) && awaiting() ? { "min-height": `${peekTranscriptHeight(p.id)}px` } : undefined}>
          <Show
            when={!awaiting() || !!receipt || viewItems().length > 0}
            fallback={
              <>
                <Show when={receipt}>
                  {(r) => (
                    <>
                      <LaunchStatus destination={missionDestination(mission(), r())} mission={mission()} goal={missionGoal(mission(), r())} onForceSlot={forceSlotHandler()} forceSlotPending={forceSlotPending()} />
                      <UserTurn text={r().prompt} images={r().images} pending={working()} onSend={p.id && !participant() ? sendEditedPrompt : undefined} />
                      <Show when={working()}>
                        <MissionPending destination={missionDestination(mission(), r())} label={phaseLabel()} onForceSlot={forceSlotHandler()} forceSlotPending={forceSlotPending()} />
                      </Show>
                    </>
                  )}
                </Show>
                <DelayedTranscriptSkeleton />
              </>
            }
          >

            {/* A sent follow-up supersedes the previous run's banner: it must go
                with the send, not when the turn starts ~1 s later (a second
                shift of the transcript under the new message). */}
            <Show when={mission() && !(awaitingTurn() || optimisticList().some(item => !item.waiting && !item.failed)) && (!missionPhase(mission(), activity()).moving || ["Checking submission", "Checking remote job"].includes(missionPhase(mission(), activity()).label))}>
              <LaunchStatus destination={missionDestination(mission(), receipt)} mission={mission()} activity={activity()} transcriptPending={awaiting() || syncing()} goal={missionGoal(mission(), receipt)} onResume={goalRecovery() ? undefined : () => void actOnRecovery("resume")} onCancelRecovery={() => void actOnRecovery("cancel")} onResetRedeemed={() => void refresh()} recoveryPending={recoveryPending()} onForceSlot={forceSlotHandler()} forceSlotPending={forceSlotPending()} />
            </Show>
            <Transcript recoveryActions={recoveryActions} sizeKey={p.id ? `m:${p.id}` : undefined} initialBottom={Boolean(p.id && !hasPendingSearchTarget(p.id))} backend={mission()?.backend} loadToolCall={p.id ? (callId => loadFullToolCall(p.id!, callId)) : undefined} sending={handoff()?.promoted ? handoff()?.id : undefined} working={working()} workingLabel={(missingActivity() === "loading" && "Loading activity…") || (p.id && !clientPlaced() && livePresentationActivity(p.id)) || (awaiting() && p.id && (transcriptVersion(), peekTranscript(p.id)?.activity)) || `${phaseLabel()} on ${missionDestination(mission(), receipt)}…`} onForceSlot={forceSlotHandler()} forceSlotPending={forceSlotPending()} prepareSearch={prepareSearch} needsPrepareSearch={needsPrepareSearch} items={nonQueuedViewItems()} pending={working() && !activity()} onSend={p.id && !participant() ? sendEditedPrompt : undefined} onOpenSource={openOriginalSource()} onResume={!goalRecovery() && !busy() && !localQueueActive() && (clientPlaced() || (!remoteQueuedIds().length && !items().some(i => i.kind === "user" && i.queued))) && ((missionPhase(mission(), false).failed && missionPhase(mission(), false).label !== "Cancelled") || visibleViewItems().some(item => item.kind === "error" && item.terminal)) ? resume : undefined} checkpoints={checkpoints()} onRestoreCheckpoint={!participant() ? setPendingCheckpointRevert : undefined} />
            <Show when={awaiting() && viewItems().length === 0}><ActivitySkeleton /></Show>
            <Show when={showTurnRecap()}>
              <Suspense><TurnRecap mission={mission() ?? undefined} items={viewItems()} busy={busy()} onDraft={text=>setSideRevision({text,append:false})} /></Suspense>
            </Show>
            <ErrorToast
              error={!resendKnown() && resend()?.state === "error" ? resend()?.error : null}
              title="Couldn’t send your message"
              onDismiss={() => setResend(r => (r?.state === "error" ? { ...r, error: undefined } : r))}
              action={{ label: "Retry", primary: true, run: () => void deliverResend() }}
            />
            <Show when={!resendKnown() ? resend() : undefined}>{row=><div class="resend-feedback">
              <UserTurn text={row().text}/>
              <div class="resend-status" role="status">{row().state==='error' ? "Not sent" : row().state==='sending' ? (row().waiting ? "Sending · queued after the current turn…" : "Sending…") : row().waiting ? "Queued after the current turn" : "Sent"}
                <Show when={row().state==='error'}><button type="button" onClick={()=>void deliverResend()}>Retry</button></Show>
              </div>
            </div>}</Show>
            <Show when={clientPlaced() && localActivities(p.id).some(a => a.background || a.id.startsWith("task:"))}>
              <AgentActivity items={localActivities(p.id).filter(a => a.background || a.id.startsWith("task:"))} running={localRunActive(p.id)} completed={activityShouldCollapse(mission()?.status, localRunActive(p.id))} />
            </Show>
            <Suspense><NativeInteraction mission={p.id} active={clientPlaced() ? localRunActive(p.id) : busy()} remote={!clientPlaced()} items={viewItems()} onSend={text => sendMsg(text, [], [])} /></Suspense>
            <Show when={!sendError()}>
              <MissionFailure recoveryActions={recoveryActions} mission={mission()} active={busy() || localQueueActive() || working() || !!sentOverStop() || (awaiting() && mission()?.status_message === "Model error") || (!clientPlaced() && !hasMissionFailure() && (remoteQueuedIds().length > 0 || items().some(i => i.kind === "user" && i.queued)))} error={clientPlaced() ? localFailure(p.id) : undefined} localLogin={clientPlaced() && localBinding(p.id)?.accountSource !== "core"} onResume={goalRecovery() ? undefined : resume} onOpenSource={openOriginalSource()} failureInTranscript={!!latestTurnError()} />
            </Show>
          </Show>

          <Show when={refreshing()}><div class="agent-wait-status" role="status">Refreshing conversation…</div></Show>
        </div>
      </div>
      <div class="dock" ref={floatingDock}>
        <JumpToLatest pinned={pin.pinned} onJump={pin.pin} />
        <div class="col">
          <div class="mission-progress">
            <Show when={missingActivity() === "stalled" || (readStalled() && !viewItems().length)}><div class="agent-wait-status" role="status">Activity hasn’t loaded. <button type="button" class="error-notice-link" onClick={() => void retryRead()}>Retry</button></div></Show>
          <NextReminder mission={p.id} active={isSlotActive()} busy={busy()} archived={isArchived(mission()?.status)} />
            <Show when={remoteGoal()}>{goal => <div class="remote-goal-status"><span role="status">{remoteGoalStatusLabel(goal(), mission()?.status, goalReason())}</span>
              <Show when={goalRecovery() && !participant() && mission()?.run_generation}>
                <button type="button" class="error-notice-link primary" disabled={resumingGoal()} onClick={() => void resumeGoal()}>{resumingGoal() ? "Resuming…" : "Resume Goal"}</button>
              </Show>
            </div>}</Show>
          </div>
          <Show when={shouldMountSideQuestions()}><Suspense><SideQuestions mission={p.id} onPanelMount={scrollIfPinned} active={p.active !== false} items={viewItems()} ref={attachSideQuestionsHandle} onTransfer={text=>setSideRevision({text,append:true})}/></Suspense></Show>
          <Show keyed when={unresolvedTransfer()}>{row =>
            <div class="resend-status" role="status">Queue removal unconfirmed · {row.text.slice(0, 100)}
              <button type="button" onClick={() => void copyText(row.text).catch(e => setSendError(errorText(e)))}>Copy message</button>
              <button type="button" onClick={() => {
                const scope = remoteSendScope(p.id);
                if (scope && unresolved().includes(row)) void retireRemoteSend(scope, row.id, null)
                  .then(() => reloadTransfers(n => n + 1)).catch(e => setSendError(errorText(e)));
              }}>Discard copy</button>
            </div>}
          </Show>
          <Show keyed when={!sendError() && (!!failedDraft()?.journal || failedDraft()?.detached) && failedDraft()}>{row =>
            <div class="resend-status" role="status">{row === overlappingDraft() ? "Matching message already visible · Retry may send twice" : "Send unconfirmed"} · {row.text.slice(0, 100)}
              <button type="button" onClick={() => row.retry?.()}>Retry</button>
              <button type="button" onClick={() => void discardFailed(row.id).catch(e => setSendError(errorText(e)))}>Discard</button>
            </div>}
          </Show>
          <RemoteQueue mission={p.id} active={p.active !== false}
            terminal={isTerminalMission()}
            ref={handle => remoteQueue = handle}
            editing={editingQueued()} editDisabled={queuedEdit.sendBusy()}
            onEdit={row => void queuedEdit.start(row)}
            prepareImmediate={prepareImmediate}
            transferScope={remoteSendScope(p.id)}
            onSendImmediate={sendRemoteImmediate}
            pending={!clientPlaced() && !sendError() ? optimisticList().filter(item => item.waiting && !item.failed).map(item => ({id:item.id,content:item.text})) : undefined}
            confirmed={confirmedRemote()}
            liveEdit={remoteLiveEdits()}
            delivered={deliveredRemote()}
            onRetract={id=>{
              endHandoff(p.id,id);
              setItems(previous=>removeUsers(previous,item=>!item.queued&&item.messageId===id));
              liveEvents=liveEvents.filter(event=>event.type!=="user_message"||event.data?.queued||event.data?.id!==id);
              held=held.filter(event=>event.type!=="user_message"||event.data?.queued||event.data?.id!==id);
            }}
            onSendNowAccepted={(id,live)=>{ if(live)endHandoff(p.id,id); }}
            onEdited={(id,content)=>{
              setItems(previous=>mapUsers(previous,item=>item.queued&&item.messageId===id?{...item,text:content}:item));
              liveEvents=liveEvents.map(event=>event.type==="user_message"&&event.data?.queued&&event.data?.id===id?{...event,data:{...event.data,content}}:event);
            }}
            onPoll={setClaims} onRows={reconcileRemoteQueue} onCancel={id=>{
            setItems(previous=>removeUsers(previous,item=>!!item.queued&&item.messageId===id));
            liveEvents=liveEvents.filter(event=>event.type!=="user_message"||!event.data?.queued||event.data?.id!==id);
          }}/>
          <QueuedMessages mission={p.id} editing={editingQueued()} editDisabled={queuedEdit.sendBusy()} delivered={activeTranscriptUserIds()} deliveredTexts={activeTranscriptUserTexts()} pending={clientPlaced() && !sendError() && !editingQueued() ? optimisticList().filter(item => item.waiting && !item.failed).map(item => ({id:item.id,text:item.text})) : undefined} onCancelPending={id => drafts.remove(id)} onEdit={row=>void queuedEdit.start(row)}/>
          <Show when={mission()?.local_sync_pending && mission()?.local_sync_error}>
            {(syncError) => (
              <div class="dock-sync-note is-error" role="status">
                <i class="dock-sync-dot" aria-hidden="true" />
                <span>{syncError()}</span>
              </div>
            )}
          </Show>
          <Show when={missingQuestionList(nonQueuedViewItems(), mission()?.status)}>
            <div class="dock-sync-note" role="status">
              <span>The agent left out the questions.</span>
              <button type="button" class="error-notice-link" onClick={() => setSideRevision({
                text: "Please list all the questions you mentioned in your last reply as numbered text here, including any choices. Wait for my answers.",
                append: true,
              })}>Draft a request for the list</button>
            </div>
          </Show>
          <Composer
            active={p.active !== false}
            allowConcurrentSend
            revision={sideRevision()}
            onBtw={askSideQuestion}
            onOpenBtw={openSideQuestions}
            placeholder={goalRecovery() ? "Send an ordinary follow-up" : "Send follow-up"}
            disabled={!p.id}
            picker={false}
            busy={busy()}
            onPending={beginSend}
            onDetachedFailure={(id, text, images, retry) => {
              if (!composerOwned.delete(id)) return;
              if (drafts.find(id)?.journal) { drafts.setFailed(id, true); return; }
              endHandoff(p.id, id);
              drafts.upsert({ id, text, images, retry, detached: true, failed: true, waiting: false, postedAt: Date.now() });
            }}
            onSendError={setSendError}
            onSend={async (text,images,_files,attemptId)=>{
              const id=editingQueued();
              if (!id) {
                if (attemptId && !drafts.has(attemptId)) {
                  composerOwned.delete(attemptId);
                  return false;
                }
                const accepted = await sendMsg(text, images, followAttach(), attemptId);
                const retained = !accepted && attemptId && drafts.has(attemptId);
                if (attemptId && (accepted || retained)) composerOwned.delete(attemptId);
                return retained ? "retained" as const : accepted;
              }
              usageTelemetry.action("message_edit","queue");
              if(queuedEdit.editingRemote()&&remoteQueue){
                // Edit in place: the row updates now and keeps its id and place;
                // the chip clears at once and a refusal reverts with a toast.
                const queue=remoteQueue;
                const version=connectionVersion(), target=p.id;
                let stagedText=text;
                if(images.length){
                  try{
                    const paths=await stageRemoteImages(images,mission());
                    if(staleMission()||p.id!==target||version!==connectionVersion())return false;
                    stagedText=imagePrompt(text,paths,images);
                  }catch(e){
                    if(!staleMission()&&p.id===target&&version===connectionVersion()){
                      setSendError(e instanceof Error?e.message:String(e));
                    }
                    return false;
                  }
                }
                const revertFinish=queuedEdit.finish(false);
                const result=await queue.editInPlace(id,stagedText);
                if(staleMission()||p.id!==target||version!==connectionVersion())return false;
                if(result==="failed"){
                  revertFinish(text,images);
                  return false;
                }
                if(result!=="unsupported")return true;
                revertFinish(text,images);
                const saved=await queue.replaceEdited(
                  id,
                  ()=>sendMsg(text,images,followAttach()),
                  async after=>{
                    const project=mission()?.project;
                    const attachItems=project?await loadAttachItems(project).catch(()=>[]):[];
                    for(const r of after){
                      const cleanText=messagePresentation(r.content).text;
                      const chips=project?mentionedChips(cleanText,attachItems):[];
                      await sendMsg(cleanText,[],chips,crypto.randomUUID());
                    }
                  },
                );
                if(saved)queuedEdit.finish(false);
                return saved;
              }
              return queuedEdit.saveLocal(edit=>sendMsg(text,images,followAttach(),id as ReturnType<typeof crypto.randomUUID>,edit));
            }}
            onDraft={(text,_hasAttach,images)=>queuedEdit.trackDraft(text,images)}
            onSendBusy={queuedEdit.setSendBusy} editingQueued={queuedEdit.composerEdit()}
            onEmptySubmit={sendQueueFromComposer}
            onEditFirstQueued={editFirstQueued}
            onStop={stopM}
            goalUnavailable={goalUnavailable()}
            keepStopVisible={!participant() && remoteGoal()?.phase === "active"}
            scope={`m:${p.id}`}
            uploadTarget={clientPlaced() ? "local" : missionAssignedNode(mission()) ?? "core"}
            backend={mission()?.backend}
            projectSlug={mission()?.project ?? undefined}
            workspaceId={mission()?.workspace_id && mission()?.workspace_id !== "00000000-0000-0000-0000-000000000000" ? mission()?.workspace_id : undefined}
            missionId={p.id}
            onAttachments={setFollowAttach}
          />
          <ErrorToast title="Couldn’t send your message" error={p.launchError} actions={[...(p.onRetryLaunch ? [{ label: "Retry", run: p.onRetryLaunch, primary: true }] : []), ...(p.onDiscardLaunch ? [{ label: "Discard", run: p.onDiscardLaunch }] : [])]} />
          <Show when={coreRestarting()}><div class="send-retry-status" role="status">Orb is restarting, retrying…</div></Show>
          <ErrorToast error={sendError()} title="Couldn’t send your message" onDismiss={() => setSendError(null)}
            action={failedDraft() ? { label: "Retry", dismiss: false, run: () => { const draft = failedDraft(); if (draft?.retry) draft.retry(); else if (draft) void sendMsg(draft.text, draft.images, followAttach(), draft.id); } } : undefined} />
          <ErrorToast error={error() || queueError()} title="Couldn’t load the conversation" action={{ label: "Retry", run: () => {
            setDetailError(null);
            setTranscriptError(null);
            setQueueError(null);
            const snap = p.id ? peekTranscript(p.id) : undefined;
            const resume = snap?.answerObservation?.action === "retry" && snap.cursor === snap.answerObservation.through;
            return Promise.all([refresh(true), resync(true, !!snap?.answerIncomplete && !resume)]);
          } }} onDismiss={() => { setDetailError(null); setTranscriptError(null); setQueueError(null); }} />
          <MissionDock bindRecovery={setPickers} mission={mission()} active={isSlotActive()} items={viewItems()} usedTokens={estimatedTokens()} tokenLimit={contextMetric()?.limit_tokens} destination={missionDestination(mission(), receipt)} syncing={syncing()} onMission={applyDockMission} onError={setDetailError} onClearError={() => setSendError(null)} onFork={p.onFork} />
        </div>
      </div>
      <Show when={pendingCheckpointRevert()}>
        {(cp) => (
          <ConfirmDialog
            title={`Revert workspace to Turn ${cp().turn}?`}
            description={`Uncommitted changes since Turn ${cp().turn} (${cp().commit.slice(0, 7)}) will be replaced. Orb saves an automatic backup ref before restoring.`}
            action={revertingCheckpoint() ? "Reverting…" : "Revert workspace"}
            destructive
            onConfirm={() => void confirmRevertCheckpoint()}
            onClose={() => { if (!revertingCheckpoint()) setPendingCheckpointRevert(null); }}
          />
        )}
      </Show>
    </>
  );
}
