import {
  formatAutoManagedTarget,
  isAdminOnlyNode,
  isAgentSpawnedManagedNode,
  isAutoManagedTarget,
  isManagedNode,
  isUserManagedNode,
  missionNode,
  nodeLabel,
} from "./machines/nodes";
import {
  claimManagedMachineOwner,
  createManagedMachine,
  destroyManagedMachine,
  is24hCommitmentSize,
  managedCatalog,
  managedError,
  providerLabel,
  refreshManagedCatalog,
  sizeLabel,
  usableManagedProviders,
  usd,
  type ManagedProviderInfo,
  type ManagedSize,
} from "./managedMachineModel";
import {
  AgentSpawnedVmsToggle,
  CloudVmProviderRows,
  dismissSubmenuOnSiblingHover,
  type ActiveProviderSubmenu,
} from "./MachineCloudMenu";
import { swallow } from "./log";
import { localAccountSource, setLocalAccountSource, supportsCoreAccounts, type LocalAccountSource } from "./localAccounts";
import { navigateOverlayItems } from "./overlayNavigation";
import { Popover } from "./Popover";
import {cachedMachineDestinations,cacheMachineDestinations,preferSparkAdministration} from "./machineDestinations";
import {connectionVersion, isAdminUser} from "./api";
import { Select } from "./Select";
import { For, Show, createMemo, createEffect, createSignal, onCleanup, onMount } from "solid-js";
import { ErrorNotice } from "./ErrorNotice";
import { cancelMission, getMission, isClientPlacement, type HarnessChoice, type Mission } from "./api";
import { machineIdentity, nativeInvoke } from "./clientRuns";
import { missionClientLabel, runsOnThisDevice } from "./thisDevice";
import { clientPlacementDevice } from "./missionTree";
import { localBinding, localRunActive, pollLocal, refreshLocalAgents, stopLocal } from "./localAgents";
import { setClientMissionStatus } from "./api";
import { deliverAssistantText } from "./clientLink";
import { MachineLoadBadge, byLeastLoaded, machineLoadTitle } from "./machineLoad";
import { lastMissionNode, recalledLaunch, rememberMissionNode } from "./missionLaunch";
import { TransferInventory, formatBytes } from "./TransferInventory";
import { TransferSelection, selectionRequest, selectionTotals, type Choice } from "./TransferSelection";
import { activeTransfer, activateTransfer, copyTransfer, inspectTransfer, inventoryTransfer, machineLabel, sameMachine, selectTransfer, snapshotTransfer, transferRequest, verifyTransfer, type Destination, type Machine, type TransferAction, type TransferView, type WorkspaceInventory } from "./machineTransfer";
import { isP2QueuePaused, type RequestPriority } from "./transportScheduler";

type Loaded = { view: TransferView; rows: Destination[]; client?: string };
const loads = new Map<string, { promise: Promise<Loaded>; priority?: RequestPriority }>();
/** Shares an in-flight request, e.g. a preload, with the menu that opens meanwhile.
 * A settled result is never reused: transfer actions must be read fresh. */
export function loadMachineDestinations(missionId: string, force = false, priority?: RequestPriority): Promise<Loaded> {
  const key = `${connectionVersion()}:${missionId}`;
  const pending = loads.get(key);
  if (pending && !force && (pending.priority !== "p2" || priority === "p2" || !isP2QueuePaused())) {
    return pending.promise;
  }
  const version = connectionVersion();
  const promise = (async () => {
    const local = async (): Promise<Destination> => {
      if (!nativeInvoke()) return { machine: { kind: "client", id: "unavailable" }, label: "This computer", available: false, reason: "Open Orb desktop to use this computer" };
      // A recent scan is enough to list harnesses; launching re-validates.
      const [id, installed] = await Promise.all([machineIdentity(), refreshLocalAgents(false)]);
      return { machine: { kind: "client", id }, label: "This computer", available: true, harnesses: installed.filter(c => c.installed).map(c => c.id) };
    };
    const [view, computer] = await Promise.all([inspectTransfer(missionId, priority), local()]);
    if (view.version !== 1) throw new Error("Update the connected backend to enable machine transfer.");
    const rows = preferSparkAdministration([computer, ...view.destinations], row => row.machine.kind === "node" ? row.machine.id : undefined)
      .map(row => row.machine.kind === "node" && row.machine.id === "dgx-spark-admin" ? { ...row, label: nodeLabel(row.machine.id) }
        : row.machine.kind === "node" && isManagedNode({ id: row.machine.id }) && nodeLabel(row.machine.id) !== row.machine.id ? { ...row, label: nodeLabel(row.machine.id) } : row);
    if (version === connectionVersion()) cacheMachineDestinations(rows);
    return { view, rows, client: computer.machine.kind === "client" ? computer.machine.id : undefined };
  })();
  const entry = { promise, priority };
  loads.set(key, entry);
  const settle = () => { if (loads.get(key) === entry) loads.delete(key); };
  promise.then(settle, settle);
  return promise;
}
/** Forget reusable loads (connection reset, tests). */
export function forgetMachineDestinationLoads() { loads.clear(); }
/** Warm the machine list in the background; failures surface when the menu opens. */
export function preloadMachineDestinations(missionId: string) { void loadMachineDestinations(missionId, false, "p2").catch(swallow("changeMachine.preload", { mission: missionId })); }

export function ChangeMachine(p: { mission: Mission; choices: HarnessChoice[]; choicesFor?: (machine: Machine) => HarnessChoice[]; onDestination?: (machine: Machine) => void; onClose: () => void; onMoved: (mission: Mission) => void }) {
  const [destinations, setDestinations] = createSignal<Destination[]>(cachedMachineDestinations());
  const [selected, setSelected] = createSignal<Destination>();
  const [action, setAction] = createSignal<TransferAction>();
  const [viewSource, setViewSource] = createSignal<Machine>();
  const [backend, setBackend] = createSignal(p.mission.backend ?? "");
  const [model, setModel] = createSignal(p.mission.model_override ?? "");
  const [loading, setLoading] = createSignal(true);
  const [ready, setReady] = createSignal(false);
  const [busy, setBusy] = createSignal(false);
  const [stage, setStage] = createSignal("");
  const [progress, setProgress] = createSignal(0);
  const [error, setError] = createSignal("");
  const [inventory, setInventory] = createSignal<WorkspaceInventory>();
  const [choice, setChoice] = createSignal<Choice>({});
  const [light, setLight] = createSignal(true);
  const [accountSource, setAccountSource] = createSignal<LocalAccountSource>(localAccountSource(backend()));
  createEffect(() => {
    const b = backend();
    setAccountSource(supportsCoreAccounts(b) ? localAccountSource(b) : "local");
  });
  const [providerSubmenu, setProviderSubmenu] = createSignal<ActiveProviderSubmenu | undefined>();
  const [agentVmsOpen, setAgentVmsOpen] = createSignal(false);
  const [pendingCloudSpec, setPendingCloudSpec] = createSignal<{ provider: ManagedProviderInfo; size: ManagedSize } | null>(null);
  let spawnedVmId: string | undefined;
  let cancelled = false;
  let alive = true;
  let root!: HTMLDivElement;
  let client: string | undefined;
  let requestKey = crypto.randomUUID();
  createEffect(() => {
    const node = missionNode(p.mission);
    if (node && p.mission.id) rememberMissionNode(p.mission.id, node);
  });
  const recalledRemoteNode = () => {
    const node = recalledLaunch(p.mission.id)?.nodeId;
    return node && node !== "local" && node !== "core" ? node : undefined;
  };
  const current = (): Machine => {
    const pending = action();
    if (pending && activeTransfer(pending)) return pending.source;
    const inspected = viewSource();
    if (inspected) return inspected.kind === "client" && inspected.id === "unknown" && client ? { kind: "client", id: client } : inspected;
    if (p.mission.machine_transfer?.destination) return p.mission.machine_transfer.destination;
    if (runsOnThisDevice(p.mission) || recalledLaunch(p.mission.id)?.nodeId === "local") return { kind: "client", id: client ?? "unknown" };
    if (isClientPlacement(p.mission)) return { kind: "client", id: clientPlacementDevice(p.mission)?.id ?? "another-device" };
    const node = missionNode(p.mission) ?? recalledRemoteNode() ?? lastMissionNode(p.mission.id);
    return node ? { kind: "node", id: node } : { kind: "core" };
  };
  const sourceLabel = () => destinations().find(d => sameMachine(d.machine, current()))?.label ??
    (current().kind === "client" && !runsOnThisDevice(p.mission) ? missionClientLabel(p.mission) : null) ?? machineLabel(current());
  const running = () => localRunActive(p.mission.id) || ["active", "pending", "running", "starting"].includes(p.mission.status);
  createEffect(() => { const destination = selected()?.machine; if (destination) p.onDestination?.(destination); });
  const destinationChoices = () => selected() && p.choicesFor ? p.choicesFor(selected()!.machine) : p.choices;
  const models = () => destinationChoices().find(c => c.backend.id === backend())?.models ?? [];
  const availableHarnesses = () => destinationChoices().filter(c => c.backend.id === "antigravity" ? c.models.length > 0 : !selected()?.harnesses || selected()!.harnesses!.includes(c.backend.id));
  const harnessCompatible = () => backend() === "antigravity" ? models().length > 0 : !selected()?.harnesses || selected()!.harnesses!.includes(backend());
  const compatible = () => harnessCompatible() && (backend() !== "antigravity" || models().some(option => option.value === model()));
  const fail = (e: unknown) => setError(e instanceof Error ? e.message : String(e));
  const loadKey = (d: Destination) => d.machine.kind === "node" ? d.machine.id : d.machine.kind;
  const managed = (d: Destination) => d.machine.kind === "node" && isManagedNode({ id: d.machine.id });
  // This computer and Core keep their place; usable nodes go least busy first; managed machines last.
  const ordered = createMemo(() => {
    const admin = isAdminUser();
    const rows = destinations().filter(
      d => admin || (d.machine.kind !== "core" && !(d.machine.kind === "node" && isAdminOnlyNode({ id: d.machine.id }))),
    );
    const node = (d: Destination) => d.machine.kind === "node";
    const sorted = [...rows.filter(d => !node(d)), ...byLeastLoaded(rows.filter(d => node(d) && d.available), loadKey), ...rows.filter(d => node(d) && !d.available)];
    return [...sorted.filter(d => !managed(d)), ...sorted.filter(managed)];
  });
  const nonManaged = createMemo(() => ordered().filter(d => !managed(d)));
  const userManaged = createMemo(() =>
    ordered().filter(d => managed(d) && isUserManagedNode({ id: d.machine.kind === "node" ? d.machine.id : undefined, owner_kind: d.owner_kind })),
  );
  const agentManaged = createMemo(() =>
    ordered().filter(d => managed(d) && isAgentSpawnedManagedNode({ id: d.machine.kind === "node" ? d.machine.id : undefined, owner_kind: d.owner_kind })),
  );
  let features: string[] | undefined;
  const load = async (force = false) => {
    setLoading(true); setReady(false); setError("");
    const version=connectionVersion();
    try {
      const {view,rows,client:id}=await loadMachineDestinations(p.mission.id,force);
      if (!alive || version!==connectionVersion()) return;
      client=id;
      features=view.features;
      setViewSource(view.source);
      setDestinations(rows);
      setReady(true);
      const previous=selected();
      if(previous){
        const prevNodeId=previous.machine.kind==="node"?previous.machine.id:undefined;
        if(!isAutoManagedTarget(prevNodeId)){
          setSelected(rows.find(row=>sameMachine(row.machine,previous.machine)));
        }
      }
      queueMicrotask(() => {if(!root?.contains(document.activeElement))root?.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus();});
      const pending = [...view.actions].reverse().find(activeTransfer);
      if (pending) {
        setAction(pending); setBackend(pending.backend); setModel(pending.model ?? ""); setLight(Boolean(pending.light));
        setSelected(rows.find(r => sameMachine(r.machine, pending.destination)) ?? { machine: pending.destination, label: machineLabel(pending.destination), available: true });
      }
    } catch (e) { if (alive && version===connectionVersion()) fail(e); }
    finally { if (alive) setLoading(false); }
  };
  onMount(() => {
    void load();
    void refreshManagedCatalog();
  });
  let previousCloudSelection: { target: Destination; spec: { provider: ManagedProviderInfo; size: ManagedSize } } | undefined;
  const cleanupSpawnedVm = (restoreSelection = false) => {
    if (!spawnedVmId) return;
    const id = spawnedVmId;
    spawnedVmId = undefined;
    if (restoreSelection && previousCloudSelection && alive) {
      requestKey = crypto.randomUUID();
      setPendingCloudSpec(previousCloudSelection.spec);
      setSelected(previousCloudSelection.target);
    }
    previousCloudSelection = undefined;
    void destroyManagedMachine(id).catch(swallow("changeMachine.destroySpawnedVm", { id }));
  };
  onCleanup(() => { alive = false; cancelled = true; });
  const ensureProvisionedDestination = async (target: Destination): Promise<Destination> => {
    const targetNodeId = target.machine.kind === "node" ? target.machine.id : undefined;
    const spec = pendingCloudSpec();
    if (!isAutoManagedTarget(targetNodeId) || !spec) return target;
    setStage(`Starting ${providerLabel(spec.provider.provider)} ${sizeLabel(spec.size.size)} VM…`);
    const spawned = await createManagedMachine({
      provider: spec.provider.provider,
      size: spec.size.size,
      wait: true,
      reason: `change_machine: ${p.mission.title || p.mission.id.slice(0, 8)}`,
      ...(is24hCommitmentSize(spec.size) ? { allow_24h_commitment: true } : {}),
    }).catch(e => {
      throw new Error(managedError(e));
    });
    spawnedVmId = spawned.id;
    previousCloudSelection = { target, spec };
    void refreshManagedCatalog(true);
    if (cancelled) {
      cleanupSpawnedVm(true);
      throw new Error("Transfer cancelled before preparation.");
    }
    const resolved: Destination = {
      machine: { kind: "node", id: spawned.node_id },
      label: spawned.name || nodeLabel(spawned.node_id),
      available: true,
      harnesses: target.harnesses,
    };
    setPendingCloudSpec(null);
    setSelected(resolved);
    return resolved;
  };
  const stopSource = async () => {
    if (current().kind === "client") {
      await stopLocal(p.mission.id, { cancelWakeups: false });
      const result = await pollLocal(p.mission.id).catch(error => {
        if (/no local run/i.test(String(error))) return { done: true, text: "" };
        throw error;
      });
      if (!result.done) throw new Error("The local agent has not stopped yet.");
      // A normal completion handler may already have saved/settled this run.
      const latest = await getMission(p.mission.id, { includeHistory: false });
      if (["active", "pending"].includes(latest.status)) {
        try {
          await deliverAssistantText(p.mission.id, result.text);
          await setClientMissionStatus(p.mission.id, "interrupted");
        } catch (error) {
          if (["active", "pending"].includes((await getMission(p.mission.id, { includeHistory: false })).status)) throw error;
        }
      }
    } else {
      await cancelMission(p.mission.id);
      for (let i = 0; i < 40; i++) {
        const latest = await getMission(p.mission.id, { includeHistory: false });
        if (!["active", "pending"].includes(latest.status) && (!latest.execution?.state || latest.execution.state === "terminal")) return;
        await new Promise(resolve => setTimeout(resolve, 250));
      }
      throw new Error("The source has not confirmed termination. Wait, then retry.");
    }
  };
  const prepare = async () => {
    const target = selected(); if (!target || busy() || !ready() || !target.available || !compatible()) return;
    cancelled = false; setBusy(true); setError(""); setStage("Preparing workspace…");
    try {
      if (current().kind === "client" && !localBinding(p.mission.id)) throw new Error("Open this conversation on its source computer before moving it.");
      if (running()) await stopSource();
      const resolvedTarget = await ensureProvisionedDestination(target);
      setStage("Preparing workspace…");
      let a: TransferAction = action() ?? await transferRequest<TransferAction>(p.mission.id, { op: "prepare", destination: resolvedTarget.machine, client_id: client, client_root: localBinding(p.mission.id)?.cwd, idempotency_key: requestKey, backend: backend(), model: model(), effort: backend() === p.mission.backend ? p.mission.model_effort : "" });
      setAction(a);
      // A source that cannot list its folders yet snapshots everything, as before.
      const found = await inventoryTransfer(a);
      if (found) { setChoice({}); setInventory(found); }
      else { a = await snapshotTransfer(a); setAction(a); }
      setStage("");
    } catch (e) { fail(e); if (!action()) cleanupSpawnedVm(true); } finally { if (cancelled && action()) await cancel(); setBusy(false); }
  };
  const fits = () => { const found = inventory(); if (!found) return true; const t = selectionTotals(found, choice()); return t.bytes <= found.limits.bytes && t.files <= found.limits.files; };
  const snapshot = async () => {
    let a = action(); const found = inventory(); if (!a || !found || busy()) return;
    cancelled = false; setBusy(true); setError(""); setStage("Reading workspace…");
    try {
      await selectTransfer(a, selectionRequest(found.rows, choice()));
      a = await snapshotTransfer(a); setAction(a); setInventory(undefined); setStage("");
    } catch (e) { fail(e); } finally { if (cancelled && action()) await cancel(); setBusy(false); }
  };
  const finishMove = async (a: TransferAction) => {
    setStage(a.light ? "Staging conversation…" : "Copying workspace…");
    a = await copyTransfer(a, (done, total) => setProgress(total ? done / total : 1), () => cancelled, features);
    if (cancelled) throw new Error("Transfer cancelled before activation.");
    setStage("Verifying destination…"); a = await verifyTransfer(a); setAction(a);
    if (cancelled) throw new Error("Transfer cancelled before activation.");
    setStage("Activating destination…"); const mission = await activateTransfer(a, { accountSource: a.destination.kind === "client" && supportsCoreAccounts(a.backend) ? accountSource() : undefined });
    const claimedVmId = spawnedVmId;
    spawnedVmId = undefined;
    previousCloudSelection = undefined;
    if (claimedVmId) {
      await claimManagedMachineOwner(claimedVmId, p.mission.id)
        .then(() => refreshManagedCatalog(true))
        .catch(swallow("changeMachine.claimSpawnedVm", { id: claimedVmId }));
    }
    p.onMoved(mission); p.onClose();
  };
  const moveLight = async () => {
    const target = selected(); if (!target || busy() || !ready() || !target.available || !compatible()) return;
    cancelled = false; setBusy(true); setError(""); setStage("Preparing transfer…");
    try {
      if (current().kind === "client" && running() && !localBinding(p.mission.id)) throw new Error("Open this conversation on its source computer to stop it before moving.");
      if (running()) await stopSource();
      const resolvedTarget = await ensureProvisionedDestination(target);
      setStage("Preparing transfer…");
      let a: TransferAction = action() ?? await transferRequest<TransferAction>(p.mission.id, { op: "prepare", light: true, destination: resolvedTarget.machine, client_id: client, idempotency_key: requestKey, backend: backend(), model: model(), effort: backend() === p.mission.backend ? p.mission.model_effort : "" });
      setAction(a);
      if (!a.manifest) {
        if (a.source.kind === "client" && !localBinding(p.mission.id)) throw new Error("Update the connected backend to move without workspace files.");
        const found = await inventoryTransfer(a);
        if (found) await selectTransfer(a, { omit: found.rows.map(r => r.path), include: [] });
        a = await snapshotTransfer(a); setAction(a);
      }
      await finishMove(a);
    } catch (e) {
      fail(e);
      if (!action()) cleanupSpawnedVm(true);
      if (cancelled && action()) await cancel();
    } finally { setBusy(false); }
  };
  const move = async () => {
    const a = action(); if (!a || busy()) return;
    cancelled = false; setBusy(true); setError("");
    try {
      await finishMove(a);
    } catch (e) {
      fail(e);
      if (cancelled) await cancel();
    } finally { setBusy(false); }
  };
  const cancel = async () => {
    const a = action();
    try {
      if (a) await transferRequest(p.mission.id, { op: "cancel", transfer_id: a.id });
      cleanupSpawnedVm();
      p.onClose();
    } catch (e) { fail(e); }
  };
  const STEPS = ["Prepare", "Copy", "Verify", "Activate"];
  // The step in hand: preparing until an inventory exists, then the stage of the move.
  const step = () => !action()?.manifest ? 0 : stage().startsWith("Verifying") ? 2 : stage().startsWith("Activating") ? 3 : 1;
  const back = () => { cleanupSpawnedVm(); previousCloudSelection = undefined; setPendingCloudSpec(null); setSelected(undefined); setError(""); queueMicrotask(() => root.querySelector<HTMLButtonElement>('[role="menuitem"]:not(:disabled)')?.focus()); };
  const renderDestinationRow = (d: Destination) => (
    <button
      class="menu-item"
      role="menuitem"
      disabled={!d.available || sameMachine(d.machine, current())}
      title={d.reason ?? `${d.label} · ${machineLoadTitle(loadKey(d))}`}
      onClick={() => {
        setProviderSubmenu(undefined);
        setPendingCloudSpec(null);
        setSelected(d);
        setError("");
        queueMicrotask(() => root.querySelector<HTMLSelectElement>("select")?.focus());
      }}
    >
      <span>{d.label}<Show when={d.reason}><small>{d.reason}</small></Show></span>
      <span class="machine-transfer-end"><MachineLoadBadge machine={loadKey(d)} /><span>{sameMachine(d.machine, current()) ? "✓" : "›"}</span></span>
    </button>
  );
  return <Popover ref={el => {root = el;}} class={`machine-transfer-menu ${selected() ? "transfer-dialog" : ""}`} label="Change machine" width={360} placement="top-start" busy={busy()} onClose={() => { setProviderSubmenu(undefined); if(action()) void cancel(); else { cleanupSpawnedVm(); p.onClose(); } }} onKeyDown={e => {if (!selected()) navigateOverlayItems(e, root, "[role=menuitem]");}}>
    <Show when={!selected()}>
      <div onMouseOver={(e) => dismissSubmenuOnSiblingHover(e, providerSubmenu(), () => setProviderSubmenu(undefined))}>
      <div class="menu-group">Change machine…</div>
      <Show when={loading()}><div class="menu-group" role="status">{destinations().length?"Updating machines…":"Checking machines…"}</div></Show>
      <For each={nonManaged()}>{renderDestinationRow}</For>
      <CloudVmProviderRows
        providers={usableManagedProviders()}
        catalog={managedCatalog()}
        subtitle="starts on move"
        activeSubmenu={providerSubmenu()}
        onSubmenuChange={setProviderSubmenu}
        onSelectSize={(prov, size) => {
          const targetId = formatAutoManagedTarget(prov.provider, size.size);
          const allowedHarnesses = [
            "claudecode",
            "codex",
            "pi",
            "opencode",
            ...(managedCatalog().settings?.antigravity_on_managed !== false ? ["antigravity"] : []),
          ];
          setProviderSubmenu(undefined);
          setPendingCloudSpec({ provider: prov, size });
          setSelected({
            machine: { kind: "node", id: targetId },
            label: nodeLabel(targetId),
            available: true,
            harnesses: allowedHarnesses,
          });
          setError("");
          queueMicrotask(() => root.querySelector<HTMLSelectElement>("select")?.focus());
        }}
      />
      <Show when={userManaged().length > 0}>
        <div class="menu-sep" />
        <div class="machine-section-label">Your VMs</div>
        <For each={userManaged()}>{renderDestinationRow}</For>
      </Show>
      <Show when={agentManaged().length > 0}>
        <div class="menu-sep" />
        <AgentSpawnedVmsToggle
          count={agentManaged().length}
          expanded={agentVmsOpen()}
          onToggle={() => setAgentVmsOpen(v => !v)}
        />
        <Show when={agentVmsOpen()}>
          <For each={agentManaged()}>{renderDestinationRow}</For>
        </Show>
      </Show>
      </div>
    </Show>
    <Show when={selected()}>
      <header class="transfer-head">
        <Show when={!action() && !busy()}><button type="button" class="icon-btn sm" aria-label="Choose another machine" title="Choose another machine" onClick={back}><svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M10 3.5 5.5 8l4.5 4.5" /></svg></button></Show>
        <div><strong>Continue on {selected()!.label}</strong><small>{sourceLabel()} → {selected()!.label}</small></div>
      </header>
      <ol class="transfer-steps" aria-label="Transfer progress">
        <For each={STEPS}>{(name, i) => <li classList={{ done: i() < step(), current: i() === step() }} aria-current={i() === step() ? "step" : undefined}>{name}</li>}</For>
      </ol>
      <div class="transfer-body">
        <Show when={loading()}><p role="status">{destinations().length?"Updating machines…":"Checking machines…"}</p></Show>
        <Show when={selected()?.reason}><p role="status">{selected()!.reason}</p></Show>
        <Show when={pendingCloudSpec() && is24hCommitmentSize(pendingCloudSpec()!.size)}>
          <p role="status">
            Requires a {pendingCloudSpec()!.size.min_billing_hours ?? 24}-hour minimum billing commitment ({usd(pendingCloudSpec()!.size.usd_per_hour * (pendingCloudSpec()!.size.min_billing_hours ?? 24))} minimum) once started.
          </p>
        </Show>
        <Show when={!action()?.manifest && !inventory()}><p>{light() ? "Moves the conversation only; no workspace files are transferred. The agent waits for your next message." : "The conversation and selected workspace files move together. The agent waits for your next message."}</p></Show>
        <Show when={!action()}>
          <div class="transfer-options">
            <label>Harness<Select aria-label="Transfer harness" value={backend()} disabled={busy()} onChange={e => { setBackend(e.currentTarget.value); setModel(destinationChoices().find(c => c.backend.id === e.currentTarget.value)?.models[0]?.value ?? ""); }}>
              <Show when={!harnessCompatible()}><option value={backend()} disabled>{backend()} — unavailable</option></Show>
              <For each={availableHarnesses()}>{c => <option value={c.backend.id} selected={c.backend.id === backend()}>{c.backend.name}</option>}</For>
            </Select></label>
            <label>Model<Select aria-label="Transfer model" value={model()} disabled={busy()} onChange={e => setModel(e.currentTarget.value)}><For each={models()}>{m => <option value={m.value} selected={m.value === model()}>{m.label}</option>}</For></Select></label>
            <Show when={selected()?.machine.kind === "client" && supportsCoreAccounts(backend())}>
              <label>Accounts<Select aria-label="Transfer accounts" value={accountSource()} disabled={busy()} onChange={e => {
                const next = e.currentTarget.value as LocalAccountSource;
                setAccountSource(next);
                setLocalAccountSource(backend(), next);
              }}>
                <option value="core" selected={accountSource() === "core"}>Core accounts</option>
                <option value="local" selected={accountSource() === "local"}>Local login</option>
              </Select></label>
            </Show>
            <label>Files<Select aria-label="Transfer files" value={light() ? "light" : "workspace"} disabled={busy()} onChange={e => setLight(e.currentTarget.value === "light")}>
              <option value="light" selected={light()}>Light — no files</option>
              <option value="workspace" selected={!light()}>Transfer workspace files…</option>
            </Select></label>
          </div>
          <Show when={!compatible()}><p>Choose a harness and model available on this machine.</p></Show>
        </Show>
        <Show when={!action()?.manifest && inventory()}>{found => <TransferSelection inventory={found()} choice={choice()} disabled={busy()} onChoice={setChoice} />}</Show>
        <Show when={!action()?.light ? action()?.manifest : undefined}>{m => <TransferInventory manifest={m()} />}</Show>
        <Show when={error()}><ErrorNotice error={error()} /></Show>
      </div>
      <footer class="transfer-foot">
        <Show when={busy() && stage()}><div class="transfer-status" role="status"><span>{stage()}</span><Show when={stage().startsWith("Copying")}><span>{Math.round(progress() * 100)}% of {formatBytes(action()?.manifest?.bytes ?? 0)}</span><progress max="1" value={progress()} /></Show></div></Show>
        <div class="transfer-actions">
          <button class="pill" disabled={stage() === "Activating destination…" && busy()} onClick={() => busy() ? cancelled = true : void cancel()}>Cancel</button>
          <Show when={action()?.manifest} fallback={<Show when={inventory()} fallback={<button class="pill on" disabled={!ready() || busy() || !selected()?.available || !compatible() || !model()} onClick={() => void (light() ? moveLight() : prepare())}>{light() ? (running() ? "Stop and move" : `Move to ${selected()!.label}`) : (running() ? "Stop and prepare" : "Prepare transfer")}</button>}><button class="pill on" disabled={busy() || !fits()} onClick={() => void snapshot()}>Continue</button></Show>}>
            <Show when={!busy()}><button class="pill on" onClick={() => void move()}>Move to {selected()!.label}</button></Show>
          </Show>
        </div>
      </footer>
    </Show>
    <Show when={error() && !selected()}><ErrorNotice error={error()} /><Show when={!loading()}><button class="menu-item" onClick={() => void load(true)}>Retry</button></Show></Show>
  </Popover>;
}
