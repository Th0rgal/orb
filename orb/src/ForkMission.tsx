import { isClientPlacement } from "./missionTree";
import { ForkConflict, isForkOf, readExistingFork } from "./forkApi";
import { isHarness } from "./harnesses";
import { CodexSpeedPicker, missionSpeed, requireSpeedSupport } from "./CodexSpeedPicker";
import { localBinding } from "./localAgents";
import { runsOnThisDevice } from "./thisDevice";
import { missionAssignedNode } from "./machines/nodes";
import { connectionVersion, getMission, transferFence, shortModelLabel, type CodexServiceTier, type HarnessChoice, type Mission } from "./api";
import { ErrorNotice } from "./ErrorNotice";
import { For, Show, createEffect, createMemo, createSignal, on, onCleanup, onMount } from "solid-js";
import { effortLabel, supportedEfforts } from "./effort";
import { Menu } from "./Menu";
import { usageTelemetry } from "./usageTelemetry";
import {
  checkPending,
  destinationStartupOutcome,
  dismissChangedTransfer,
  isDefinitiveRefusal,
  observeTransferDestination,
  putTransfer,
  recordForkConflict,
  releaseAbandonedTransfer,
  restoreTransfer,
  sourceStopped,
  transferScope,
  resetTransfersForTest,
  retryTransferArchive,
  stopSource,
  targetKey,
  transferForDestination,
  transferForSource,
  updateTransfer,
  watchTransferDestination,
  withTransferLock,
  type HarnessTransfer,
  type TransferArchiveState,
  type TransferStage,
} from "./forkTransfer";

export {
  destinationStartupOutcome,
  observeTransferDestination,
  resetTransfersForTest,
  retryTransferArchive,
  stopSource,
  transferForDestination,
  transferForSource,
  type HarnessTransfer,
  type TransferArchiveState,
  type TransferStage,
};

export type CloudHandoffTarget = { id: string; label: string; remoteNodeId: string | null };

export function ForkMission(p: {
  mission: Mission;
  choices: HarnessChoice[];
  destination: string;
  targets?: CloudHandoffTarget[];
  targetId?: string;
  onTargetChange?: (id: string) => void;
  anchor?: HTMLElement;
  onOpen?: () => void;
  onClose: () => void;
  onFork: (mission: Mission) => void;
}) {
  const isCloudSource = () => Boolean(p.mission.backend?.startsWith("cloud_"));
  const initialBackend = () => (!isCloudSource() && p.mission.backend ? p.mission.backend : p.choices[0]?.backend.id ?? "");
  const [backend, setBackend] = createSignal(initialBackend());
  const [speed, setSpeed] = createSignal<CodexServiceTier>(missionSpeed(p.mission));
  const [model, setModel] = createSignal(isCloudSource() ? "" : (p.mission.model_override ?? ""));
  const [modelAnchor, setModelAnchor] = createSignal<HTMLButtonElement>();
  const [effortAnchor, setEffortAnchor] = createSignal<HTMLButtonElement>();
  const [busy, setBusy] = createSignal(false), [error, setError] = createSignal("");
  /** The conversation an abandoned transfer had already created. */
  const [earlier, setEarlier] = createSignal<Mission>();
  const [localTargetId, setLocalTargetId] = createSignal(p.targetId ?? p.targets?.[0]?.id ?? "");
  createEffect(() => { if (p.targetId !== undefined) setLocalTargetId(p.targetId); });
  const activeTargetId = () => p.targetId !== undefined ? p.targetId : localTargetId();
  const selectedTarget = () => p.targets?.find(t => t.id === activeTargetId()) ?? p.targets?.[0];
  const isLocalSource = () => !isCloudSource() && runsOnThisDevice(p.mission);
  const remoteTargetNodeId = () => isCloudSource() ? (selectedTarget()?.remoteNodeId ?? null) : (isLocalSource() ? null : missionAssignedNode(p.mission));
  const choices = () => p.choices.find(choice => choice.backend.id === backend())?.models ?? [];
  const unavailable = (id: string) => !!remoteTargetNodeId() && (!isHarness(id) || id === "vibe");
  const menuTitle = () => isCloudSource() ? "Continue in workspace" : "Transfer to another agent";
  const existing = createMemo(() => transferForSource(p.mission.id));
  const lockedSubmitted = createMemo(() => {
    const t = existing();
    return !!t && (t.stage === "preparing" || t.stage === "source_stopped" || t.stage === "destination_starting" || (t.stage === "running" && t.archiveState !== "archived"));
  });

  // Returning to the same source must not revive an earlier picker action.
  let pickerScope: { key: string; version: number } | undefined;
  let disposed = false;
  onCleanup(() => { disposed = true; });
  onMount(() => p.onOpen?.());
  createEffect(on(() => [transferScope(p.mission.id), connectionVersion()] as const, ([key, version]) => {
    if (pickerScope?.key === key && pickerScope.version === version) return;
    pickerScope = { key, version };
    setError("");
    setEarlier(undefined);
    try { restoreTransfer(p.mission.id); }
    catch (e) { setError(String(e)); }
    const saved = transferForSource(p.mission.id);
    // Read Core only when this conversation visibly ran again. Offline, or while another
    // window is transferring, the saved request and its Retry stay.
    if (saved?.stage === "source_stopped" && (p.mission.run_generation ?? 0) > (saved.fence?.expected_run_generation ?? Infinity)) void withTransferLock(async () => { await release(saved); }).catch(() => {});
  }));
  // The harness catalog refreshes while the menu is open (e.g. late Antigravity models),
  // which re-renders the rows. Hand open submenus the live row so they stay beside it.
  const live = (anchor: HTMLButtonElement | undefined, selector: string) => anchor && !anchor.isConnected ? anchor.closest('[role="menu"]')?.querySelector<HTMLButtonElement>(selector) ?? document.querySelector<HTMLButtonElement>(selector) ?? undefined : anchor;
  createEffect(on(() => p.choices, () => queueMicrotask(() => {
    setModelAnchor(a => live(a, `.fork-harnesses [data-backend="${CSS.escape(backend())}"]`));
    setEffortAnchor(a => live(a, `.fork-models [data-model="${CSS.escape(model())}"]`));
  }), { defer: true }));

  // Another window can change the stored endpoint without invalidating the
  // memoized menu. Re-read the live scope before using any delayed result.
  const pickerGuard = (sourceId: string) => {
    const owner = pickerScope;
    return () => !disposed && p.mission.id === sourceId && !!owner?.key && owner === pickerScope &&
      owner.version === connectionVersion() && transferScope(sourceId) === owner.key;
  };

  /** Unlock the menu when the saved transfer can no longer finish. */
  const release = async (attempt: HarnessTransfer) => {
    const current = pickerGuard(attempt.sourceId);
    const released = await releaseAbandonedTransfer(attempt, current);
    if (released && current()) { setError(""); setEarlier(released.destination); }
    return !!released;
  };

  const openDestination = async (attempt: HarnessTransfer) => {
    const current = pickerGuard(attempt.sourceId);
    const id = attempt.destination?.id ?? attempt.destinationId;
    const active = () => current() && transferForSource(attempt.sourceId) === attempt;
    const verifyReceipt = () => {
      // Successful archiving consumes the pending receipt before navigation.
      if (attempt.archiveState !== "archived") checkPending(attempt);
      else if (localStorage.getItem(transferScope(attempt.sourceId)) !== null)
        throw new Error("Saved transfer changed. Reload before continuing.");
    };
    if (!id || !active()) return;
    setBusy(true); setError("");
    try {
      verifyReceipt();
      const child = attempt.destination ?? await getMission(id, { fresh: true, coreOnly: true, includeHistory: false });
      if (!active()) return;
      verifyReceipt();
      // A read-only preview remains available even if model settings changed.
      if (child.id !== id || (!attempt.destination && !isForkOf(child, attempt.sourceId))) {
        throw new Error("Could not verify the destination conversation.");
      }
      p.onFork(child);
    } catch (e) {
      if (active()) setError(e instanceof Error ? e.message : String(e));
    } finally { if (!disposed) setBusy(false); }
  };

  const fork = async (effort = "") => {
    const source = p.mission;
    const sourceId = source.id;
    const version = connectionVersion(), scope = transferScope(sourceId);
    // An acknowledged stop or creation belongs to its original account and
    // source even if the picker has since closed or switched conversations.
    const connected = () => version === connectionVersion() && scope === transferScope(sourceId);
    const active = pickerGuard(sourceId);
    const current = existing();
    if (!scope) { setError("Wait for the connected account before transferring."); return; }
    if (busy()) return;
    if (!active()) { setError("Connection changed. Reopen this menu before transferring."); return; }
    if (current?.stage === "running" && current.archiveState === "failed") {
      setBusy(true); setError("");
      try {
        const archived = await retryTransferArchive(sourceId, active);
        if (!active()) return;
        if (archived) {
          const finished = transferForSource(sourceId);
          if (finished?.payload === current.payload && finished.archiveState === "archived") await openDestination(finished);
        } else setError(transferForSource(p.mission.id)?.error ?? "Could not archive the original conversation.");
      } finally { if (!disposed) setBusy(false); }
      return;
    }
    if (current?.stage === "destination_starting" && current.destination) {
      p.onFork(current.destination);
      return;
    }
    const retryingUncertain = current?.stage === "source_stopped";
    if (!retryingUncertain && (!backend() || unavailable(backend()) || !choices().some(choice => choice.value === model()))) return;
    const targetNodeId = remoteTargetNodeId();
    const sig = retryingUncertain ? current.targetSignature : targetKey(backend(), model(), effort, speed(), targetNodeId);
    // If an earlier transfer to this exact target already created a destination that failed
    // before starting, reuse that receipt and open it instead of spawning a duplicate writer.
    if (!retryingUncertain && current?.stage === "failed" && current.targetSignature === sig && current.destination) {
      p.onFork(current.destination);
      return;
    }

    setBusy(true); setError("");
    let attempt = current;
    const stillCurrent = () => connected() && transferForSource(sourceId) === attempt;
    const requireCurrent = () => {
      if (!stillCurrent()) throw new Error("Connection changed.");
      if (attempt?.stage === "source_stopped") checkPending(attempt);
      else if (localStorage.getItem(scope) !== null) throw new Error("Saved transfer changed. Reopen this menu before continuing.");
    };
    const closed = new Error("Transfer menu closed.");
    const beforeDispatch = () => {
      requireCurrent();
      if (!active()) throw closed;
    };
    try {
      await withTransferLock(submit);
    } catch (e) {
      if (active()) setError(e instanceof Error ? e.message : String(e));
    } finally { if (!disposed) setBusy(false); }

    async function submit() {
      if (!active() || !stillCurrent()) return;
      let checkingReceipt = retryingUncertain;
      try {
        requireCurrent();
        let fence = retryingUncertain ? current.fence : undefined;
        let payload = retryingUncertain ? current.payload : undefined;
        if (!payload) {
          // Only a saved payload can reuse an existing request identity.
          const pendingKey = crypto.randomUUID();
          const nextPayload = {
            backend: backend(),
            model_override: model(),
            model_effort: effort,
            service_tier: backend() === "codex" ? speed() : undefined,
            ...(isCloudSource() && targetNodeId ? { remote_node_id: targetNodeId } : {}),
            id: pendingKey,
            idempotency_key: pendingKey,
          };
          attempt = putTransfer({
            sourceId,
            targetSignature: sig,
            payload: nextPayload,
            stage: "preparing",
            archiveState: "idle",
          });
          if (backend() === "codex") await requireSpeedSupport(model(), speed(), undefined, !!localBinding(sourceId));
          if (isLocalSource()) {
            const { checkLocalForkHarness } = await import("./localFork");
            await checkLocalForkHarness(source, backend());
          }
          beforeDispatch();
          const stopped = await stopSource(sourceId, undefined, beforeDispatch);
          requireCurrent();
          if (stopped.id !== sourceId || !sourceStopped(stopped) || stopped.superseded_by_mission_id) {
            throw new Error("The original conversation changed. Refresh before transferring.");
          }
          fence = transferFence(stopped);
          payload = isCloudSource() || isLocalSource() || isClientPlacement(stopped) || isClientPlacement(source)
            ? nextPayload : { ...nextPayload, archive_after_fork: fence };
          attempt = putTransfer({ sourceId, targetSignature: sig, payload, fence, stage: "source_stopped", archiveState: "idle" });
        }
        const { forkWithLocalBinding } = await import("./localFork");
        if (!active() || !stillCurrent() || !fence || !attempt) return;
        const savedId = retryingUncertain ? current.destinationId : undefined;
        let child = savedId ? await readExistingFork(savedId, sourceId, payload) : undefined;
        if (retryingUncertain) {
          if (!active() || !stillCurrent()) return;
          const stopped = await getMission(sourceId, { fresh: true, coreOnly: true, includeHistory: false });
          if (!active() || !stillCurrent()) return;
          checkPending(attempt);
          if (payload.archive_after_fork && stopped.id === sourceId && stopped.status === "acknowledged" &&
              stopped.superseded_by_mission_id === payload.idempotency_key &&
              stopped.state_revision === fence.expected_state_revision + 1 &&
              stopped.run_generation === fence.expected_run_generation + 1) {
            child ??= await readExistingFork(payload.idempotency_key, sourceId, payload);
            if (!active() || !stillCurrent()) return;
            checkPending(attempt);
          } else if (stopped.id !== sourceId || !sourceStopped(stopped) || (stopped.superseded_by_mission_id ?? "") !== "" ||
              stopped.state_revision !== fence.expected_state_revision || stopped.run_generation !== fence.expected_run_generation) {
            if (await release(current).catch(() => false)) return;
            if (!active() || !stillCurrent()) return;
            const message = "The original or destination conversation changed. Review both before continuing.";
            putTransfer({ ...current, conflict: true, error: message });
            setError(message);
            return;
          }
        }
        checkingReceipt = false;
        const next = child ?? await forkWithLocalBinding(source, payload, beforeDispatch);
        if (!stillCurrent()) return;
        checkPending(attempt);
        if (!next?.id || next.id === sourceId || (savedId && savedId !== next.id)) throw new Error("Invalid destination receipt.");
        if (!active()) {
          // Acknowledge the child without navigating, watching or archiving.
          // An explicit retry verifies this ID instead of issuing another POST.
          if (!savedId) putTransfer({ sourceId, targetSignature: sig, payload, fence, destinationId: next.id, stage: "source_stopped", archiveState: "idle" });
          return;
        }
        const immediate = destinationStartupOutcome(next, []);
        if (immediate === "running") {
          putTransfer({ sourceId, targetSignature: sig, payload, fence, destination: next, stage: "running", archiveState: "idle" });
          void retryTransferArchive(sourceId);
        } else if (immediate === "failed") {
          putTransfer({ sourceId, targetSignature: sig, payload, fence, destination: next, stage: "failed", archiveState: "idle" });
        } else {
          putTransfer({ sourceId, targetSignature: sig, payload, fence, destination: next, stage: "destination_starting", archiveState: "idle" });
          watchTransferDestination(sourceId, next.id);
        }
        p.onFork(next);
        usageTelemetry.action("fork", "mission");
      } catch (e) {
        if (!stillCurrent() || (e === closed && attempt?.stage === "source_stopped")) return;
        const message = (e instanceof Error ? e.message : String(e))
          .replace("The original mission has not been changed.", "The original conversation is retained; it may have been stopped.");
        if (attempt?.stage === "source_stopped") {
          try {
            checkPending(attempt);
            if (e instanceof ForkConflict) {
              recordForkConflict(attempt, message);
              if (active()) setError(message);
              return;
            }
          } catch (error) {
            if (active()) setError(error instanceof Error ? error.message : String(error));
            return;
          }
        }
        if (checkingReceipt || attempt?.destinationId) { if (active()) setError(message); return; }
        if (attempt?.stage === "preparing" || (attempt?.stage === "source_stopped" && isDefinitiveRefusal(e))) {
          updateTransfer(sourceId, () => undefined);
        } else if (attempt?.stage === "source_stopped") {
          putTransfer({ ...attempt, error: message });
        }
        if (!active()) return;
        setError(message);
        setEffortAnchor(undefined);
        setModelAnchor(undefined);
      }
    }
  };

  const dismiss = async (attempt: HarnessTransfer) => {
    const current = pickerGuard(attempt.sourceId);
    if (busy() || !current() || transferForSource(attempt.sourceId) !== attempt) return;
    setBusy(true);
    try {
      if (await dismissChangedTransfer(attempt, current) && current()) {
        setModelAnchor(undefined);
        setEffortAnchor(undefined);
        setError("");
      }
    } catch (e) {
      if (current() && transferForSource(attempt.sourceId) === attempt) setError(e instanceof Error ? e.message : String(e));
    } finally { if (!disposed) setBusy(false); }
  };

  const openModels = (id: string, anchor: HTMLButtonElement) => {
    if (busy() || lockedSubmitted() || unavailable(id)) return;
    if (id !== backend()) setSpeed("standard");
    setBackend(id); setEffortAnchor(undefined); setModelAnchor(anchor);
  };
  const showArchiveRetry = () => existing()?.stage === "running" && existing()?.archiveState === "failed";
  const displayError = () => error() || existing()?.error || "";
  const effectiveDestination = () => selectedTarget()?.label ?? p.destination;

  return <Menu label={menuTitle()} class="fork-harnesses" anchor={p.anchor} placement={p.anchor ? "right-start" : "top-start"} busy={busy()} onClose={() => { if (!busy()) p.onClose(); }}>
    <Show when={!p.anchor}><div class="menu-group">{menuTitle()}</div></Show>
    <Show when={isCloudSource() && (p.targets?.length ?? 0) > 1}>
      <div class="menu-group">Destination</div>
      <For each={p.targets ?? []}>{target => <button type="button" class={`menu-item ${selectedTarget()?.id === target.id ? "on" : ""}`} role="menuitemradio" aria-checked={selectedTarget()?.id === target.id} disabled={busy() || lockedSubmitted()}
        onClick={() => { if (!busy() && !lockedSubmitted()) { setLocalTargetId(target.id); setEffortAnchor(undefined); setModelAnchor(undefined); p.onTargetChange?.(target.id); } }}>
        {target.label}
      </button>}</For>
      <div class="menu-sep" />
    </Show>
    <For each={p.choices}>{choice => <button type="button" class="menu-item" role="menuitem" data-backend={choice.backend.id} aria-haspopup="menu" aria-expanded={!!modelAnchor() && backend() === choice.backend.id} disabled={busy() || lockedSubmitted() || unavailable(choice.backend.id)}
      title={unavailable(choice.backend.id) ? "Not supported on this remote workspace" : choice.backend.name}
      onMouseEnter={e => openModels(choice.backend.id, e.currentTarget)} onClick={e => openModels(choice.backend.id, e.currentTarget)}
      onKeyDown={e => { if (e.key === "ArrowRight") { e.preventDefault(); e.stopPropagation(); openModels(choice.backend.id, e.currentTarget); } }}>
      {choice.backend.name}<span class="menu-chevron" aria-hidden="true">›</span>
    </button>}</For>
    <Show when={modelAnchor()}>{anchor => <Menu label="Choose a model" class="fork-models" anchor={anchor()} placement="right-start" busy={busy()} onClose={() => { if (!busy()) setModelAnchor(undefined); }}>
      <For each={choices()}>{choice => {
        const choose = (anchor: HTMLButtonElement) => { if (busy() || lockedSubmitted()) return; setModel(choice.value); if (supportedEfforts(backend()).length) setEffortAnchor(anchor); else void fork(); };
        return <button type="button" class="menu-item" role="menuitem" data-model={choice.value} disabled={busy() || lockedSubmitted()} aria-haspopup={supportedEfforts(backend()).length ? "menu" : undefined}
          title={isCloudSource() ? `Continue with ${shortModelLabel(choice.label)} · fresh workspace on ${effectiveDestination()}` : `Transfer to ${shortModelLabel(choice.label)} · same workspace on ${effectiveDestination()}`}
          onClick={e => choose(e.currentTarget)} onMouseEnter={e => { if (!busy() && !lockedSubmitted() && supportedEfforts(backend()).length) { setModel(choice.value); setEffortAnchor(e.currentTarget); } }}
          onKeyDown={e => { if (e.key === "ArrowRight" && supportedEfforts(backend()).length) { e.preventDefault(); e.stopPropagation(); choose(e.currentTarget); } }}>
          {shortModelLabel(choice.label)}<Show when={supportedEfforts(backend()).length}><span class="menu-chevron" aria-hidden="true">›</span></Show>
        </button>;
      }}</For>
      <Show when={!choices().length}><div class="menu-group">No models available</div></Show>
      <Show when={effortAnchor()}>{anchor => <Menu label="Choose effort" class="fork-effort-menu" anchor={anchor()} placement="right-start" busy={busy()} onClose={() => { if (!busy()) setEffortAnchor(undefined); }}>
        <Show when={backend() === "codex"}><CodexSpeedPicker model={model()} value={speed()} local={!!localBinding(p.mission.id)} disabled={busy() || lockedSubmitted()} onChange={setSpeed} /></Show>
        <For each={["", ...supportedEfforts(backend())]}>{effort => <button type="button" role="menuitem" class="menu-item" disabled={busy()} onClick={() => void fork(effort)}>{effortLabel(effort || undefined, backend(), model())}</button>}</For>
        <Show when={displayError()}><ErrorNotice error={displayError()} /></Show>
      </Menu>}</Show>
      <Show when={displayError() && !effortAnchor()}><ErrorNotice error={displayError()} /></Show>
    </Menu>}</Show>
    <Show keyed when={existing()?.stage === "destination_starting" && !!existing()?.error && existing()?.destination}>
      {child => <button type="button" class="menu-item" role="menuitem" disabled={busy()} onClick={() => watchTransferDestination(p.mission.id, child.id)}>Check destination</button>}
    </Show>
    <Show when={existing()?.stage === "source_stopped" && !busy()}><button type="button" class="menu-item" role="menuitem" onClick={() => void fork()}>Retry transfer</button></Show>
    <Show when={showArchiveRetry() || (existing()?.stage === "source_stopped" && existing()?.conflict)}>
      <Show keyed when={existing()?.conflict && existing()} fallback={<div class="menu-group" role="status">The new agent is ready. Finish archiving the original.</div>}>
        {attempt => <>
          <div class="menu-group" role="status">Dismissal keeps both conversations.</div>
          <button type="button" class="menu-item" role="menuitem" disabled={busy()} onClick={() => void dismiss(attempt)}>Dismiss this transfer</button>
        </>}
      </Show>
      <Show when={showArchiveRetry()}><button type="button" class="menu-item" role="menuitem" disabled={busy()} onClick={() => void fork()}>Retry archiving</button></Show>
    </Show>
    <Show keyed when={(showArchiveRetry() || !!existing()?.destinationId) && existing()}>
      {attempt => <button type="button" class="menu-item" role="menuitem" disabled={busy()} onClick={() => void openDestination(attempt)}>Open destination preview</button>}
    </Show>
    <Show keyed when={!existing() && earlier()}>
      {child => <>
        <div class="menu-group" role="status">An earlier transfer already opened another conversation.</div>
        <button type="button" class="menu-item" role="menuitem" disabled={busy()} onClick={() => p.onFork(child)}>Open it ({p.choices.find(choice => choice.backend.id === child.backend)?.backend.name ?? child.backend})</button>
      </>}
    </Show>
    <Show when={displayError() && !modelAnchor()}><ErrorNotice error={displayError()} /></Show>
    <Show when={busy()}><div class="menu-group" role="status">{isCloudSource() ? "Starting workspace…" : "Transferring…"}</div></Show>
  </Menu>;
}
