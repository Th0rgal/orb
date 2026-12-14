import { confirmsSend } from "./sendReconciliation";
import { swallow } from "./log";
import { pollWhileVisible } from "./poll";
import { ErrorToast } from "./toast";
import * as Ic from "./icons";
import { For, Show, createMemo, createSignal, createEffect, on, onMount, onCleanup } from 'solid-js';
import { createPinnedScroll } from './mission/pinnedScroll';
import { JumpToLatest } from './mission/JumpToLatest';
import { api, connectionVersion, getMission, getRemoteNodes, openExternalUrl, type Mission, type RemoteNodeView } from './api';
import { ForkMission, type CloudHandoffTarget } from './ForkMission';
import { harnessChoices, refreshHarnessChoices, refreshNodeAntigravityModels } from './harnessPick';
import { orbCloudHandoffStep } from './orbKernel';
import { cloudAccounts, cloudAccountLabel, cloudAttachmentBlock, cloudLaunchSeeds, defaultCloudProvider, readCloudProvider, writeCloudProvider, type CloudLaunchSeed, cloudCanSend, cloudExecution, cloudNames, cloudPhase, launchCloud, safeCloudUrl, type CloudAccount, type CloudExecution, type CloudProvider, type CloudTurn } from './cloudAgentApi';
import './cloudAgents.css';
import { ProviderLogo } from './ProviderLogo';
import { renamedTitle } from './renames';
import { Composer, floatingDock } from './composer/Composer';
import { Transcript } from './Transcript';
import type { StreamItem } from './transcriptModel';
import { ProjectPicker } from './ProjectPicker';
import { CloudModelPicker } from './CloudModelPicker';
import type { ModelParam } from './cloudAgentApi';
import { AgentChoice, AgentChoiceMenu } from './AgentChoice';
import { type DraftImage, imagePrompt, stageRemoteImages } from './imageAttachments';
import { DEFAULT_PROJECT, ensureDefaultProject, requireLaunchProject } from './defaultProject';
import { fulfillSearchTarget, hasPendingSearchTarget, pendingSearchTarget } from './searchTarget';

function splitResultWithInlineThoughts(keyPrefix: string, raw: string, isLive: boolean, existingThoughts: Set<string>): StreamItem[] {
  const out: StreamItem[] = [];
  const regex = /<think>([\s\S]*?)(?:<\/think>|$)/gi;
  let lastIndex = 0;
  let visible = '';
  let match: RegExpExecArray | null;
  let idx = 0;
  let hadThink = false;
  while ((match = regex.exec(raw)) !== null) {
    hadThink = true;
    visible += raw.slice(lastIndex, match.index);
    const closed = /<\/think>$/i.test(match[0]);
    const thought = match[1].trim();
    if (thought && !existingThoughts.has(thought)) {
      existingThoughts.add(thought);
      out.push({ kind: 'think', key: `${keyPrefix}:inline-think:${idx++}`, text: thought, done: closed || !isLive });
    }
    lastIndex = regex.lastIndex;
  }
  if (!hadThink) {
    return raw ? [{ kind: 'text', key: `${keyPrefix}:answer`, text: raw, live: isLive }] : [];
  }
  visible += raw.slice(lastIndex);
  if (visible.trim()) {
    out.push({ kind: 'text', key: `${keyPrefix}:answer`, text: visible.trim(), live: isLive });
  }
  return out;
}

function turnToStreamItems(t: CloudTurn, isWorking: boolean): StreamItem[] {
  const out: StreamItem[] = [{ kind: 'user', key: `${t.key}:prompt`, text: t.prompt }];
  const seenThoughts = new Set<string>();
  for (let idx = 0; idx < (t.steps?.length ?? 0); idx++) {
    const step = t.steps![idx];
    if (step.kind === 'think') {
      const text = step.text?.trim();
      if (text && !seenThoughts.has(text)) {
        seenThoughts.add(text);
        out.push({ kind: 'think', key: `${t.key}:step:${step.id ?? idx}`, text, done: step.done ?? !isWorking });
      }
    } else if (step.kind === 'tool') {
      const callId = step.call_id ?? step.id ?? `${t.key}:tool:${idx}`;
      const done = step.done ?? (step.status ? step.status !== 'running' : !isWorking);
      const args = step.args ?? (typeof step.input === 'string' && step.input ? { command: step.input } : step.input ?? {});
      const result = step.result ?? step.output ?? (step.error ? { error: step.error } : undefined);
      out.push({ kind: 'tool', key: `${t.key}:step:${callId}`, callId, name: step.name ?? 'tool', args, result, done });
    }
  }
  if (t.result) {
    out.push(...splitResultWithInlineThoughts(t.key, t.result, isWorking, seenThoughts));
  }
  return out;
}

export function CloudAgentPage(p: { project: string; path?: string; projects?: {id: string; name: string}[]; onProject?: (id: string) => void; onCreateProject?: () => void; onPending?: (seed: CloudLaunchSeed | null) => void; onCreated: (m: Mission) => void }) {
  const [accounts, setAccounts] = createSignal<CloudAccount[]>([]);
  const [provider, setProvider] = createSignal<CloudProvider>(defaultCloudProvider([], readCloudProvider()) );
  const [accountId, setAccountId] = createSignal('');
  const [model, setModel] = createSignal(''); const [modelParams,setModelParams]=createSignal<ModelParam[]>([]);
  const [repositoriesLoading, setRepositoriesLoading] = createSignal(true);
  const [repo, setRepo] = createSignal(''); const [ref, setRef] = createSignal('');
  const [options, setOptions] = createSignal<{models: {id: string; name?: string; displayName?: string}[]; repos: {url: string}[]}>({models: [], repos: []});
  const [error, setError] = createSignal(''); const [accountsError, setAccountsError] = createSignal(''); const [busy, setBusy] = createSignal(false); const [loaded, setLoaded] = createSignal(false);
  const [launching, setLaunching] = createSignal<CloudLaunchSeed | null>(null);
  const [open, setOpen] = createSignal<string | null>(null);
  const close = () => setOpen(null);
  let attempt: { signature: string; key: string; prompt: string } | undefined;
  let explicit = false;
  const account = () => accounts().find(a => a.provider === provider() && a.id === accountId()) ?? accounts().find(a => a.provider === provider() && a.available) ?? accounts().find(a => a.provider === provider());
  const canAttach = () => Boolean(account()?.capabilities.attachments);
  const loadAccounts = async () => {
    setAccountsError('');
    try { const list = await cloudAccounts(); setAccounts(list); setLoaded(true); if (!explicit) setProvider(defaultCloudProvider(list, readCloudProvider())); }
    catch(e) { setAccountsError(String(e)); }
  };
  createEffect(() => { void connectionVersion(); void loadAccounts(); });
  const choose = (value: CloudProvider) => {
    explicit = true; writeCloudProvider(value);
    setError(''); setProvider(value); setAccountId(''); setModel(''); setModelParams([]); setRepo(''); setRef('');
  };
  const submit = async (text: string, images: DraftImage[]) => {
    const rawPrompt = text.trim() || (images.length ? "Please look at the attached images." : "");
    const chosen = account();
    const project = p.project;
    if (busy() || !chosen?.available || !rawPrompt || !project) return false;
    if (images.length && !canAttach()) { setError(cloudAttachmentBlock(provider(), chosen) ?? ''); return false; }
    const cloud = { provider: provider(), account: chosen.id, ...(model() ? {model: model()} : {}), ...(modelParams().length ? {model_params: modelParams()} : {}), ...(repo() ? {repository: repo()} : {}), ...(ref() ? {git_ref: ref()} : {}) };
    const folder = p.path ? p.path.trim() : "";
    const signature = JSON.stringify({ prompt: rawPrompt, images: images.map(i => i.id), project, folder, cloud });
    // Show the conversation the mission will open into right away: the prompt
    // as its first bubble, the Working row and the composer in place.
    const seed: CloudLaunchSeed = { prompt: rawPrompt, images, provider: provider(), account: chosen.id };
    setBusy(true); setError(''); setLaunching(seed); p.onPending?.(seed);
    try {
      if (project === DEFAULT_PROJECT.slug) await ensureDefaultProject().catch(swallow("cloudAgents.ensureDefaultProject"));
      else await requireLaunchProject(project);
      if (attempt?.signature !== signature) {
        const sent = images.length ? imagePrompt(rawPrompt, await stageRemoteImages(images, undefined, "core"), images) : rawPrompt;
        attempt = { signature, key: crypto.randomUUID(), prompt: sent };
      }
      const m = await launchCloud({ title: rawPrompt.slice(0, 100), prompt: attempt.prompt, project, ...(folder ? { folder } : {}), cloud, idempotency_key: attempt.key });
      cloudLaunchSeeds.set(m.id, seed);
      attempt = undefined;
      p.onCreated(m);
      return true;
    } catch(e) { setError(String(e)); setLaunching(null); p.onPending?.(null); return false; }
    finally { setBusy(false); }
  };
  const picks = <div class="picks">
    <AgentChoice label="Service" value={provider()} items={Object.entries(cloudNames).map(([value,label]) => ({value,label}))} disabled={busy()}
      open={open() === 'service'} onOpen={() => setOpen('service')} onClose={close} onSelect={value => void choose(value as CloudProvider)}/>
    <Show when={account()?.available && account()?.capabilities.models}><CloudModelPicker provider={provider()} model={model()} params={modelParams()} disabled={busy()} onChange={(model,params)=>{setModel(model);setModelParams(params);}} onError={setError} onRepositories={repos=>setOptions({models:[],repos})} onRepositoriesLoading={setRepositoriesLoading}/></Show>
  </div>;
  return <>
  <Show when={launching()}>{seed => <CloudConversation id="" launch={seed()} />}</Show>
  <section class="new-agent cloud-agent-page" aria-label="Cloud agent" style={{display: launching() ? 'none' : undefined}}><div class="new-inner">
    <div class="na-meta">
      <div class="na-drop" onPointerDown={e => e.stopPropagation()}>
        <button class="na-drop-btn" aria-label="Choose project" aria-haspopup="dialog" aria-expanded={open() === 'project'} disabled={!p.onProject || busy()} onClick={e => {e.currentTarget.focus(); setOpen(open() === 'project' ? null : 'project');}}>
          {p.projects?.find(item => item.id === p.project)?.name ?? (p.project || 'No project')}
          <Show when={p.path}><span class="new-agent-folder">/ {p.path}</span></Show><Ic.ChevronDown size={12}/>
        </button>
        <Show when={open() === 'project'}><ProjectPicker projects={p.projects ?? []} selected={p.project} canCreate={!!p.onCreateProject}
          onSelect={id => {p.onProject?.(id); close();}} onClose={close} onCreate={() => {close(); p.onCreateProject?.();}}/></Show>
      </div>
      <Show when={account()}><AgentChoice label={provider()==='hermes'?'Profile':'Account'} description={account()?.label} meta value={account()!.id} items={accounts().filter(a => a.provider === provider()).map(a => ({value:a.id, label:cloudAccountLabel(a),description:a.label}))}
        icon={<ProviderLogo type={provider()}/>} suffix={<Show when={account()?.experimental}><span class="cloud-experimental" title="Experimental connector" aria-label="Experimental connector"><Ic.FlaskIcon size={13}/></span></Show>}
        disabled={busy()} open={open() === 'account'} onOpen={() => setOpen('account')} onClose={close} onSelect={id => { setAccountId(id); setModel(''); setModelParams([]); setRepo(''); setRef(''); }}/></Show>
    </div>
    {/* The shared composer, as on a new mission: "+" sits at the same left inset. */}
    <Composer tall autofocus picker={false} busy={false} onPending={() => {}} onSendError={setError}
      scope={`cloud:new:${provider()}`} placeholder="Describe a task for your cloud agent" inputLabel="Prompt" sendLabel="Create cloud agent"
      disabled={busy() || !account()?.available || !p.project}
      textOnly={!canAttach()} attachDisabledReason={cloudAttachmentBlock(provider(), account())}
      imagesOnly={canAttach() && provider() !== 'hermes'} directFileUpload={provider() === 'hermes'}
      controls={picks} onSend={submit} />
    <div class="cloud-page-details">
      <Show when={account()?.available && account()?.capabilities.repository}><div class="cloud-repository">
        <Show when={!repositoriesLoading()} fallback={<button class="na-drop-btn" disabled role="status"><Ic.Spinner size={14}/>Loading repositories…</button>}>
        <AgentChoice label="Repository" meta searchable searchLabel="Search repositories" emptyLabel="No matching repositories" value={repo()} items={[{value:'',label:'No repository'},...options().repos.map(r => ({value:r.url,label:r.url.replace(/^https?:\/\/github\.com\//, '').replace(/\.git$/, ''),description:r.url}))]}
          disabled={busy()} open={open() === 'repository'} onOpen={() => setOpen('repository')} onClose={close} onSelect={value => {setRepo(value); setRef('');}}/>
        </Show>
        <Show when={repo()}><div class="na-drop" onPointerDown={e => e.stopPropagation()}>
          <button class="na-drop-btn" aria-label="Git reference" aria-haspopup="dialog" aria-expanded={open() === 'reference'} disabled={busy()} onClick={e => {e.currentTarget.focus(); setOpen(open() === 'reference' ? null : 'reference');}}>{ref() || 'Default branch'}<Ic.ChevronDown size={12}/></button>
          <Show when={open() === 'reference'}><AgentChoiceMenu label="Git reference" meta dialog onClose={close}>
            <input class="project-search" autocapitalize="off" autocorrect="off" spellcheck={false} aria-label="Branch or Git reference" placeholder="Default branch" value={ref()} onInput={e => setRef(e.currentTarget.value)} onKeyDown={e => {if(e.key === 'Enter'){e.preventDefault(); close();}}}/>
            <button class="menu-item" onClick={close}>Use {ref() || 'default branch'}</button>
          </AgentChoiceMenu></Show>
        </div></Show>
      </div></Show>
      <Show when={!account()}><p class="cloud-note" role="status">{loaded() ? 'No connected account for this service' : accountsError() ? 'Connected accounts could not be loaded.' : 'Checking connected accounts…'}</p></Show>
      <Show when={account()?.reason && !account()?.available}><p class="cloud-note" role="status">{account()?.reason}</p></Show>
      <ErrorToast error={accountsError()} title="Couldn’t load cloud accounts" background action={{ label: 'Retry', run: () => loadAccounts() }} />
      <ErrorToast error={error()} title="Couldn’t start the cloud agent" onDismiss={() => setError('')} />
    </div>
  </div></section></>;
}
export function CloudConversation(p: { id: string; active?: boolean; launch?: CloudLaunchSeed; onMission?: (m: Mission | null) => void; onOpenMission?: (m:Mission)=>void }) {
  // Between submit and the first server state, the prompt the user just sent
  // is the first bubble, so the view does not flash a loading line or jump.
  const isSlotActive = createMemo(() => p.active !== false);
  const seed = () => p.launch ?? cloudLaunchSeeds.get(p.id);
  const [children,setChildren]=createSignal<{id:string;title:string;status:string}[]>([]);
  const [execution, setExecution] = createSignal<CloudExecution>(); const [accounts, setAccounts] = createSignal<CloudAccount[]>([]);
  const [missionRecord, setMissionRecord] = createSignal<Mission | null>(null);
  const [forkOpen, setForkOpen] = createSignal(false);
  const [forkTargetId, setForkTargetId] = createSignal('core');
  const [remoteNodes, setRemoteNodes] = createSignal<RemoteNodeView[]>([]);
  let forkBtn: HTMLButtonElement | undefined;
  const [loadError, setLoadError] = createSignal(''); const [error, setError] = createSignal(''); const [busy, setBusy] = createSignal(false);
  const [model,setModel]=createSignal(''),[modelParams,setModelParams]=createSignal<ModelParam[]>([]);
  let initializedFor = '';
  createEffect(()=>{
    const e=execution();
    if(e&&initializedFor!==e.mission_id){
      initializedFor=e.mission_id;
      setModel(e.turns.at(-1)?.model ?? e.selection.model ?? '');
      setModelParams(e.turns.at(-1)?.model_params ?? e.selection.model_params ?? []);
    }
  });
  let disposed = false; let refreshing: Promise<void> | undefined; let queuedManual = false;
  const refresh = (manual = false): Promise<void> => {
    if (manual) {
      setLoadError('');
      if (!accounts().length) loadConvAccounts();
    }
    if (refreshing) { queuedManual ||= manual; return refreshing; }
    refreshing = (async () => {
      try { const [e, m] = await Promise.all([cloudExecution(p.id), getMission(p.id)]);
        if (!disposed) { setExecution(old => JSON.stringify(old) === JSON.stringify(e) ? old : e); setMissionRecord(m); p.onMission?.(m); setLoadError(''); }
        if(e.selection.provider==='hermes') {
          try {
            const result=await api<{missions:{id:string;title:string;status:string}[]}>(`/api/control/missions/${p.id}/cloud/children`);
            if(!disposed)setChildren(result.missions ?? []);
          } catch (childErr) { swallow("cloudAgents.children")(childErr); }
        }
      } catch(e) { if (!disposed) setLoadError(`Connection lost. Last observed state is preserved. ${String(e)}`); }
      finally { refreshing = undefined; if (!disposed && queuedManual) { queuedManual = false; void refresh(true); } }
    })();
    return refreshing;
  };
  const working = (t: {phase: string}) => ['queued', 'submitting', 'running', 'waiting_user', 'cancel_requested'].includes(t.phase);
  const active = () => execution()?.turns.some(working) ?? false;
  const loadConvAccounts = () => {
    void cloudAccounts().then(value => { if (!disposed) setAccounts(value); }).catch(e => { if (!disposed) setLoadError(String(e)); });
  };
  createEffect(() => { void connectionVersion(); loadConvAccounts(); });
  createEffect(() => {
    if (!p.id || !isSlotActive()) return;
    void refresh();
    const stopPoll = pollWhileVisible(() => refresh(false), 2500);
    const stopFastPoll = pollWhileVisible(() => (active() || !execution() ? refresh(false) : undefined), 750);
    onCleanup(() => { stopPoll(); stopFastPoll(); });
  });
  onCleanup(() => { disposed = true; if (p.id) p.onMission?.(null); });
  createEffect(() => { if (execution()?.turns.length) cloudLaunchSeeds.delete(p.id); });
  const selection = () => execution()?.selection ?? (seed() ? { provider: seed()!.provider, account: seed()!.account ?? '' } : undefined);
  const account = () => accounts().find(a => a.id === selection()?.account && a.provider === selection()?.provider);
  const [outgoing, setOutgoing] = createSignal<{
    id: string;
    text: string;
    images: DraftImage[];
    preparing?: boolean;
    failure?: { error: string; retry: () => void };
  }[]>([]);
  const [sendError, setSendError] = createSignal<string | null>(null);
  const pin = createPinnedScroll({ key: () => p.id });
  let scroller: HTMLDivElement | undefined;
  pin.observe();
  let outgoingScope = JSON.stringify([p.id, connectionVersion()]);
  createEffect(() => {
    const next = JSON.stringify([p.id, connectionVersion()]);
    if (outgoingScope !== next) {
      outgoingScope = next;
      setOutgoing([]);
      setSendError(null);
    }
  });
  const failedSend = () => outgoing().find(row => row.failure);
  const sendingRows = () => outgoing().filter(row => !row.failure);
  const send = async (text: string, images: DraftImage[] = [], _files?: unknown, id = crypto.randomUUID()) => {
    const current = execution();
    if ((!text.trim() && !images.length) || !current || !cloudCanSend(current)) return false;
    const mission = p.id, version = connectionVersion();
    const selectedModel = model(), params = modelParams();
    const row = { id, text, images };
    let body: string | undefined;
    const activeScope = () => !disposed && p.id === mission && connectionVersion() === version;
    const submit = async (): Promise<boolean | "retained"> => {
      if (!activeScope() || outgoing().some(item => item.id === id && !item.preparing && !item.failure)) return false;
      setOutgoing(rows => rows.some(item => item.id === id)
        ? rows.map(item => item.id === id ? row : item) : [...rows, row]);
      setSendError(null);
      pin.pin();
      try {
        if (!body) {
          const content = images.length ? imagePrompt(text, await stageRemoteImages(images, undefined, "core"), images) : text;
          body = JSON.stringify({ mission_id: mission, content, client_message_id: id,
            ...(selectedModel || params.length || current.selection.provider === "hermes"
              ? { cloud_model: selectedModel, cloud_model_params: params } : {}) });
        }
        if (!activeScope()) throw new Error("Conversation changed.");
        const receipt = await api<{ id?: string; mission_id?: string; queued?: boolean; message_accepted?: boolean }>("/api/control/message",
          { method: "POST", headers: { "Content-Type": "application/json" }, body });
        if (!receipt || typeof receipt.queued !== "boolean" || (receipt.message_accepted !== undefined && receipt.message_accepted !== true) || (receipt.mission_id !== undefined && receipt.mission_id !== mission)
            || !confirmsSend(mission, id, receipt.id)) throw new Error("Cloud send was not confirmed.");
        if (activeScope()) await refresh();
        return true;
      } catch (e) {
        if (!activeScope()) return false;
        // An exact canonical echo can win the race with a failed HTTP read.
        if (!outgoing().some(item => item.id === id)) return true;
        const failure = { error: String(e), retry: () => {
          if (outgoing().some(item => item.id === id && item.failure)) void submit();
        } };
        setOutgoing(rows => rows.map(item => item.id === id ? { ...item, failure } : item));
        void refresh();
        return "retained";
      }
    };
    return submit();
  };
  // Cloud Core echoes client_message_id as turn.key. A later prompt alone is insufficient.
  createEffect(() => {
    const current = execution();
    if (!current || current.mission_id !== p.id) return;
    const delivered = (id: string) => current.turns.some(turn => confirmsSend(p.id, id, turn.key));
    setOutgoing(rows => {
      const kept = rows.filter(row => !delivered(row.id));
      return kept.length === rows.length ? rows : kept;
    });
  });
  const cancel = async () => { setBusy(true); setError(''); try { await api(`/api/control/missions/${p.id}/cloud/cancel`, {method:'POST'}); await refresh(); } catch(e) { setError(String(e)); } finally { setBusy(false); } };
  const approve = async (run_id:string, request_id:string|undefined, choice:string) => {
    setBusy(true); setError('');
    try {await api(`/api/control/missions/${p.id}/cloud/approval`, {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({run_id,request_id,choice})});await refresh();}
    catch(e){setError(String(e));}finally{setBusy(false);}
  };
  const download = async (path: string) => { setError(''); try { const result = await api<{url?:string; content_base64?:string; name?:string}>(`/api/control/missions/${p.id}/cloud/artifact?path=${encodeURIComponent(path)}`); if (result.content_base64) { const bytes = Uint8Array.from(atob(result.content_base64), c => c.charCodeAt(0)); const blob = URL.createObjectURL(new Blob([bytes], {type:'application/octet-stream'})); const link = document.createElement('a'); link.href = blob; link.download = result.name ?? 'artifact'; link.click(); setTimeout(() => URL.revokeObjectURL(blob), 10000); return; } const url = safeCloudUrl(result.url); if (!url) throw new Error('Invalid artifact URL'); await openExternalUrl(url); } catch(e) {setError(String(e));} };
  const launchItems = (): StreamItem[] => { const s = seed(); return s && !execution()?.turns.length ? [{ kind: 'user', key: 'launch:prompt', text: s.prompt, images: s.images }] : []; };
  const launchPending = () => !execution()?.turns.length && !!seed();
  const items = (): StreamItem[] => [...launchItems(), ...(execution()?.turns ?? []).flatMap(t => turnToStreamItems(t, working(t))),
    ...outgoing().map((r): StreamItem => ({ kind: 'user', key: `outgoing:${r.id}`, text: r.text, images: r.images, messageId: r.id }))];
  createEffect(on(items, () => { if (!hasPendingSearchTarget(p.id)) queueMicrotask(pin.scrollIfPinned); }, { defer: true }));
  createEffect(on(execution, e => { if (e && !hasPendingSearchTarget(p.id)) queueMicrotask(pin.landAtBottom); }));
  let fulfillingTargetId = 0;
  createEffect(() => {
    const target = pendingSearchTarget();
    if (!target || target.missionId !== p.id || !(execution() || seed()) || fulfillingTargetId === target.requestId) return;
    fulfillingTargetId = target.requestId;
    void fulfillSearchTarget({
      missionId: p.id,
      target,
      getItems: items,
      getScroller: () => scroller,
      beginJump: pin.beginJump,
      endJump: pin.endJump,
      isCloud: true,
    });
  });
  const handoffTargets = (): CloudHandoffTarget[] => [
    { id: 'core', label: 'Core', remoteNodeId: null },
    ...remoteNodes()
      .filter(n => n.status === 'online')
      .map(n => ({ id: n.id, label: n.display_name || n.id, remoteNodeId: n.id })),
  ];
  const canHandoffToWorkspace = () => Boolean(
    p.onOpenMission && p.id && orbCloudHandoffStep({
      sourceIsCloud: true,
      isSideQuestion: false,
      targetIsNative: true,
      hasHistoryTurns: (execution()?.turns.length ?? 0) > 0,
      targetPlacementValid: true,
    }).admit,
  );
  const openHandoffMenu = () => {
    const next = !forkOpen();
    setForkOpen(next);
    if (next) {
      void refreshHarnessChoices();
      void getRemoteNodes().then(r => { if (!disposed) setRemoteNodes(r.nodes ?? []); }).catch(swallow('cloudAgents.remoteNodes'));
    }
  };
  const progress = () => {
    const t = execution()?.turns.find(working); if (!t) return;
    return t.phase === 'cancel_requested' ? 'Stopping…' : t.phase === 'queued' ? 'Queued…'
      : t.phase === 'waiting_user' ? 'Waiting for approval' : t.phase === 'submitting' ? (t.detail ?? `Opening ${cloudNames[execution()!.selection.provider]}…`)
      : t.result ? 'Writing…' : (t.detail ?? 'Working…');
  };
  return <><div class="scroll" ref={el => { scroller = el; pin.ref(el); }} onScroll={pin.onScroll}><div class="col">
    <ErrorToast error={loadError()} title="Couldn’t load the conversation" background action={{ label: 'Retry', run: () => refresh(true) }} />
    <ErrorToast error={error()} onDismiss={() => setError('')} />
    <Show when={execution() || seed()} fallback={<div class="sk-transcript" role="status" aria-label="Loading conversation" aria-busy="true"><div class="sk-lines" aria-hidden="true"><i style={{ width: "58%" }} /><i style={{ width: "86%" }} /><i style={{ width: "72%" }} /></div></div>}>
      <Transcript sizeKey={`m:${p.id || 'launch'}`} items={items()} pending={launchPending() || (active() && !sendingRows().length)} sending={sendingRows().at(-1)?.id} working={launchPending() || active() || sendingRows().length > 0} workingLabel={progress() ?? (launchPending() ? 'Working…' : 'Sending…')}/>
    </Show>
    <Show when={execution()}>{e => <>
      <Show when={children().length}><div aria-label="Delegated missions"><For each={children()}>{child=><p><button class="na-drop-btn" onClick={()=>{setError('');void getMission(child.id).then(m=>p.onOpenMission?.(m)).catch(e=>setError(String(e)));}}>{renamedTitle('mission', child.id, child.title) || child.id}</button> · {child.status}</p>}</For></div></Show>
      <For each={e().turns}>{turn => <>
        <Show when={turn.detail && !working(turn)}><p class="cloud-note">{turn.detail}</p></Show>
        <For each={turn.branches}>{branch => <p>{branch.branch} <Show when={safeCloudUrl(branch.prUrl)}>{url => <a href={url()} target="_blank" rel="noopener noreferrer">View pull request</a>}</Show></p>}</For>
        <For each={turn.artifacts.filter(a=>a.kind==='hermes_approval' && turn.phase==='waiting_user')}>{approval => <div role="group" aria-label="Hermes approval"><p>{approval.request?.command ?? 'Hermes is waiting for your approval.'}</p><For each={approval.request?.choices ?? ['once','deny']}>{choice=><button class="na-drop-btn" disabled={busy()} onClick={()=>void approve(approval.run_id ?? turn.external_id ?? '',approval.request?.request_id,choice)}>{choice==='once'?'Approve once':choice==='deny'?'Deny':choice}</button>}</For></div>}</For>
        <For each={turn.artifacts.filter(a=>!a.kind)}>{artifact => <p><button class="na-drop-btn" onClick={() => void download(artifact.path)}>Download {artifact.path}</button></p>}</For>
      </>}</For>
    </>}</Show>
  </div></div><div class="dock" ref={floatingDock}><JumpToLatest pinned={pin.pinned} onJump={pin.pin} /><div class="col">
    <Show when={!execution() && seed()}>{s => <>
      <Composer active={isSlotActive()} picker={false} textOnly scope={`cloud:${p.id || 'launch'}`} placeholder="Send follow-up" busy disabled onPending={() => {}} onSend={() => false}/>
      <div class="cloud-conversation-meta"><ProviderLogo type={s().provider}/><span>{cloudNames[s().provider]}</span><span role="status">{cloudPhase('submitting')}</span></div>
    </>}</Show>
    <Show when={execution()}>{e => <>
      <Show when={account()?.capabilities.follow_up}><Composer active={isSlotActive()} allowConcurrentSend missionId={p.id}
        onPending={(draft, id) => {
          if (!id) return;
          if (!draft) {
            // The editor restored the draft unless another owner retained it.
            setOutgoing(rows => rows.filter(row => row.id !== id || !row.preparing));
            return;
          }
          const row = { id, text: draft.text, images: draft.images, preparing: true };
          setOutgoing(rows => draft.replaces
            ? rows.map(item => item.id === draft.replaces ? row : item) : [...rows, row]);
        }}
        onDetachedFailure={(id, text, images, retry, error) => {
          const failure = { error: error ?? "Couldn’t send this message.", retry: () => {
            if (outgoing().some(row => row.id === id && row.failure)) retry();
          } };
          setOutgoing(rows => rows.map(item => item.id === id ? { id, text, images, failure } : item));
          return "retained";
        }}
        onSendError={setSendError} textOnly={!account()?.capabilities.attachments} imagesOnly={Boolean(account()?.capabilities.attachments) && e().selection.provider !== 'hermes'} directFileUpload={e().selection.provider === 'hermes'} picker={false} scope={`cloud:${p.id}`} placeholder="Send follow-up" busy={active()} disabled={!cloudCanSend(e())} onSend={send}
        onStop={account()?.capabilities.cancel && e().turns.some(t => t.phase === 'queued' || (t.external_id && ['running','submitting','waiting_user'].includes(t.phase))) ? () => void cancel() : undefined}/></Show>
      <ErrorToast error={sendError() ?? failedSend()?.failure?.error ?? null} title="Couldn’t send your message" onDismiss={() => {
          if (sendError()) setSendError(null);
          else { const failed = failedSend(); setOutgoing(rows => rows.filter(row => row !== failed)); }
        }}
        action={!sendError() && failedSend() ? { label: "Retry", dismiss: false, run: failedSend()!.failure!.retry } : undefined} />
      <div class="cloud-conversation-meta"><ProviderLogo type={e().selection.provider}/><span title={account()?.label}>{cloudNames[e().selection.provider]}<Show when={!account() || cloudAccountLabel(account()!) !== cloudNames[e().selection.provider]}> · {account() ? cloudAccountLabel(account()!) : e().selection.account}</Show></span>
        {/* Like the agent composer: model and effort are chosen below the field, not inside it. */}
        <Show when={account()?.available && account()?.capabilities.models} fallback={<>
          <Show when={model() || (e().turns.at(-1)?.model ?? e().selection.model)}><span> · {model() || e().turns.at(-1)?.model || e().selection.model}</span></Show>
          <Show when={(modelParams().find(x => x.id === 'effort')?.value ?? (e().turns.at(-1)?.model_params ?? e().selection.model_params)?.find(x => x.id === 'effort')?.value)}>{eff => <span> · {eff()}</span>}</Show>
        </>}>
          <div class="picks cloud-meta-picks"><CloudModelPicker provider={e().selection.provider} model={model()} params={modelParams()} disabled={busy()} onChange={(model,params)=>{setModel(model);setModelParams(params);}} onError={setError}/></div>
        </Show>
        <span role="status">{cloudPhase(e().turns.at(-1)?.phase ?? '')}</span>
        <Show when={canHandoffToWorkspace()}>
          <button ref={el => { forkBtn = el; }} type="button" class="na-drop-btn" aria-haspopup="menu" aria-expanded={forkOpen()} onClick={openHandoffMenu}>
            Continue in workspace
          </button>
          <Show when={forkOpen()}>
            <ForkMission
              mission={missionRecord() ?? { id: p.id, title: null, backend: `cloud_${e().selection.provider}`, status: active() ? 'active' : 'completed', history: [], created_at: '', updated_at: '' }}
              choices={harnessChoices(forkTargetId())}
              destination={handoffTargets().find(t => t.id === forkTargetId())?.label ?? 'Core'}
              targets={handoffTargets()}
              targetId={forkTargetId()}
              onTargetChange={id => { setForkTargetId(id); if (id !== 'core') void refreshNodeAntigravityModels(id); }}
              anchor={forkBtn}
              onClose={() => setForkOpen(false)}
              onFork={forked => { setForkOpen(false); p.onOpenMission?.(forked); }}
            />
          </Show>
        </Show>
        <Show when={safeCloudUrl(e().external_url)}>{url => <a href={url()} onClick={event => {event.preventDefault(); void openExternalUrl(url());}}>Open in {cloudNames[e().selection.provider]}</a>}</Show>
      </div>
    </>}</Show>
  </div></div></>;
}
