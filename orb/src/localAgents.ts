import type { LocalAccountSource } from "./localAccounts";
import { nativeInvoke } from "./native";
import { isRecord, readJson, writeJson } from "./storage";
import { HARNESS_IDS, type HarnessId } from "./harnesses";
import { getCyber, requireCyberSupport, type CyberMode } from "./cyberAccess";
import {followNative} from "./nativeInteractionStream";
import { rememberClientRunReceipt, type ClientRunReceipt } from "./clientRuns";
/**
 * Local harnesses: the CLIs installed on this computer, not a Core
 * runner. Detection and process control go through Tauri. Mention rewriting
 * is pure and tested without a desktop shell.
 */
import { bufferedOutput, type OutputEvent } from "./localStream";
import { createSignal } from "solid-js";
import { scanMentions, type AttachChip } from "./attach";
import { api, getApiUrl, getJwt, isConnected, listProjectFiles, readProjectFile } from "./api";
import { classifyConflictError } from "./conflictClassification";
import { CLIENT_DEVICE_LABEL_TAG } from "./missionTree";
import { isGooglePlanModel } from "./googleAiPlan";

function savedLocalFailures(): Record<string,string> {
  return readJson<Record<string,string>>("orb.localFailures", {}, isRecord);
}
const [localFailures, setLocalFailures] = createSignal<Record<string,string>>(savedLocalFailures());
export const localFailure = (id:string) => localFailures()[id];
export function recordLocalFailure(id:string, error:unknown) {
  const message = error == null ? "" : error instanceof Error ? error.message : String(error);
  setLocalFailures(previous => { const next={...previous}; if(message)next[id]=message;else delete next[id];
    writeJson("orb.localFailures", next); return next; });
}
export const LOCAL_HARNESSES = HARNESS_IDS;
export type LocalHarnessId = HarnessId;

const FILE_CAP = 512 * 1024;
const FOLDER_CAP = 256 * 1024;
const PATH_KEY = "orb.localAgentPaths";
const BIND_KEY = "orb.localBindings";

export interface ScanRow {
  models?: [string,string][];
  auth_error?: string | null;
  id: string;
  bin: string;
  path?: string | null;
  version?: string | null;
  installed: boolean;
  plan_supported?: boolean;
}

export type ClaudePermissionMode = "supervised" | "acceptEdits" | "auto" | "bypassPermissions";
export type WorktreeLaunchMode = "local" | "worktree" | "auto";

export interface LocalBinding {
  harness: string;
  bin: string;
  cwd: string;
  model?: string;
  effort?: string;
  sessionId?: string;
  transferId?: string;
  planMode?: boolean;
  permissionMode?: ClaudePermissionMode;
  worktreeMode?: WorktreeLaunchMode;
  /** Set by orb-locald when the mission runs on Orb Core's provider accounts. */
  accountSource?: LocalAccountSource;
  /** The Orb Core account the latest turn ran on (Antigravity on Core accounts). */
  coreAccount?: string;
}

export interface LocalFile {
  encoding?: "base64";
  rel: string;
  content: string;
}

const [installed, setInstalled] = createSignal<ScanRow[]>([]);
const runVersions = new Map<string,number>();
const launching = new Set<string>();
const [running, setRunning] = createSignal<Record<string, boolean>>({});
const [liveText, setLiveText] = createSignal<Record<string, string>>({});

export const localInstalled = installed;
export const localRunKnown = (id:string) => Object.hasOwn(running(),id);
export const localRunActive = (id: string) => !!running()[id];
export interface LocalActivity {
  id: string; label: string; done: boolean; failed: boolean;
  kind?: string; background?: boolean; tool_use_id?: string | null;
  tool_name?: string | null; args?: unknown; result?: string | null;
  detail?: string | null; error?: string | null; status?: string; started_at?: number;
  updated_at?: number; finished_at?: number | null; thinking_tokens?: number | null;
}
const [activities, setActivities] = createSignal<Record<string, LocalActivity[]>>({});
export const localActivities = (id: string) => activities()[id] ?? [];
export const localLiveText = (id: string) => liveText()[id] ?? "";

export function pathOverrides(): Record<string, string> {
  return { ...readJson<Record<string, string>>(PATH_KEY, {}, value => typeof value === "object") };
}

export function setPathOverride(id: string, path: string) {
  const next = pathOverrides();
  const trimmed = path.trim();
  if (trimmed) next[id] = trimmed;
  else delete next[id];
  writeJson(PATH_KEY, next);
}

const [bindings, setBindings] = createSignal<Record<string, LocalBinding>>({});
let bindingsReady: Promise<void> | undefined;
let bindingRevision=-1;
type BindingSnapshot={revision:number;bindings:Record<string,LocalBinding>};
const isBindingSnapshot=(v:unknown):v is BindingSnapshot=>isRecord(v)&&typeof (v as Record<string,unknown>).revision==='number'&&isRecord((v as Record<string,unknown>).bindings);
const applyBindings=(snapshot:BindingSnapshot)=>{if(snapshot.revision>=bindingRevision){bindingRevision=snapshot.revision;setBindings(snapshot.bindings);}};
/** How other devices name this computer (`client-device-label:`, docs/client-placement-device.md). */
export const thisComputerLabel = () => /Mac/.test(navigator.userAgent) ? "Mac" : "Linux computer";
export function localBinding(id: string): LocalBinding | undefined { return bindings()[id]; }
export async function rememberBinding(id: string, binding: LocalBinding) {
 await restoreLocalBindings();
 if(JSON.stringify(bindings()[id])===JSON.stringify(binding))return;
 const invoke=desktopInvoke();if(!invoke)throw Error('Native storage unavailable.');
 applyBindings(await invoke('local_binding_set',{id,binding}) as BindingSnapshot);
}
/** Bind a newly discovered fork without replacing another window's selection. */
export async function insertForkBinding(id: string, binding: LocalBinding) {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Native storage unavailable.");
  applyBindings(await invoke("local_binding_set", { id, binding, ifAbsent: true }) as BindingSnapshot);
}

/** The conversation no longer runs on this computer (a machine transfer moved it away): drop its
 * binding, so nothing treats it as local any more (docs/client-placement-device.md). An older
 * orb-locald stores the null, which reads as unbound too. */
export async function forgetBinding(id: string) {
 await restoreLocalBindings();
 if(!bindings()[id])return;
 const invoke=desktopInvoke();if(!invoke)throw Error('Native storage unavailable.');
 applyBindings(await invoke('local_binding_set',{id,binding:null}) as BindingSnapshot);
}

type Invoke = (cmd: string, args?: Record<string, unknown>) => Promise<unknown>;

export function desktopInvoke(): Invoke | null {
  return nativeInvoke() ?? null;
}

export const tauriInvoke = desktopInvoke;

export async function refreshLocalBindings(): Promise<void> {
 await restoreLocalBindings();
 const invoke=desktopInvoke();
 if(!invoke)throw new Error('Native storage unavailable.');
 try { applyBindings(await invoke('local_bindings_refresh') as BindingSnapshot); }
 catch(error) {
  // An older native shell can coexist with the updated dev frontend until restart.
  if(!/local_bindings_refresh.*(?:not found|not allowed)|(?:unknown command|command not found).*local_bindings_refresh/i.test(String(error)))throw error;
 }
}

export function restoreLocalBindings(): Promise<void> {
 if(bindingsReady)return bindingsReady;
 if(!desktopInvoke())return Promise.resolve();
 bindingsReady=new Promise<void>((resolve,reject)=>{
  let initialized=false;
  let fallbackTimer: ReturnType<typeof setTimeout> | undefined;
  const clearFallback=()=>{if(fallbackTimer!==undefined){clearTimeout(fallbackTimer);fallbackTimer=undefined;}};
  let stop=()=>{};
  const onSnapshot=(snapshot:BindingSnapshot)=>{
   applyBindings(snapshot);
   window.dispatchEvent(new Event('orb:queue-wake'));
   if(initialized)return;initialized=true;
   clearFallback();
   void (async()=>{
    let legacy:Record<string,LocalBinding>={};
    try{legacy=JSON.parse(localStorage.getItem(BIND_KEY)||'{}');}catch{/* Invalid legacy data is not imported. */}
    const invoke=desktopInvoke();
    let migrated=0;
    if(invoke&&legacy&&typeof legacy==='object'&&!Array.isArray(legacy)){
     for(const [id,binding] of Object.entries(legacy)){
      if(!snapshot.bindings[id]&&binding&&['harness','bin','cwd'].every(key=>typeof (binding as unknown as Record<string,unknown>)[key]==='string')){
       await invoke('local_binding_set',{id,binding,ifAbsent:true});
       migrated++;
      }
     }
    }
    if(migrated>0&&invoke){
     const refreshed=await invoke('local_bindings_refresh');
     if(isBindingSnapshot(refreshed))applyBindings(refreshed);
    }
    localStorage.removeItem(BIND_KEY);resolve();
   })().catch(error=>{clearFallback();bindingsReady=undefined;stop();reject(error);});
  };
  stop=followNative<BindingSnapshot>('local_bindings',{},onSnapshot,error=>{
   if(initialized)return;
   clearFallback();bindingsReady=undefined;stop();reject(error);
  });
  // Never let a dropped startup SSE / `__orb_poll_events` frame leave `bindingsReady`
  // pending indefinitely (which previously froze `rememberBinding` / `activateTransfer`).
  fallbackTimer=setTimeout(()=>{
   if(initialized)return;
   const invoke=desktopInvoke();
   const fallback=()=>({revision:Math.max(0,bindingRevision),bindings:bindings()});
   if(!invoke){onSnapshot(fallback());return;}
   void invoke('local_bindings_refresh')
    .then(snap=>{if(!initialized)onSnapshot(isBindingSnapshot(snap)?snap:fallback());})
    .catch(()=>{if(!initialized)onSnapshot(fallback());});
  },100);
  window.addEventListener('pagehide',()=>{clearFallback();bindingsReady=undefined;stop();},{once:true});
 });
 return bindingsReady;
}

const [scanning, setScanning] = createSignal(false);
export const localAgentsScanning = scanning;
let scanPromise: Promise<ScanRow[]> | undefined;
let scannedAt = 0;
let scannedPaths = "";
/** A known binary can start while inventory refreshes. Native spawn validates its path. */
export async function localAgentForLaunch(id:string):Promise<ScanRow|undefined>{
 const cached=installed().find(row=>row.id===id&&row.installed&&row.path);
 if(cached){void refreshLocalAgents(false);return cached;}
 return (await refreshLocalAgents(false)).find(row=>row.id===id&&row.installed&&row.path);
}

const localModelRequests = new Map<string, Promise<[string, string][]>>();
const LOCAL_MODEL_COMMANDS: Record<string, string> = {
  antigravity: "local_antigravity_models",
  claudecode: "local_claude_models",
  opencode: "local_opencode_models",
};
function probeLocalHarnessModels(id: string, path: string): Promise<[string, string][]> {
  const command = LOCAL_MODEL_COMMANDS[id];
  const invoke = desktopInvoke();
  if (!command || !path || !invoke) return Promise.resolve([]);
  const key = `${id}:${path}`;
  const existing = localModelRequests.get(key);
  if (existing) return existing;
  const req = invoke(command, { path })
    .then(models => {
      const list = Array.isArray(models) ? (models as [string, string][]) : [];
      setInstalled(rows => rows.map(row => row.id === id && row.path === path ? { ...row, models: list, auth_error: null } : row));
      return list;
    })
    .catch(error => {
      // A failed Claude/OpenCode probe keeps Core's list; only Antigravity requires account models.
      setInstalled(rows => rows.map(row => row.id === id && row.path === path ? { ...row, models: [], auth_error: id === "antigravity" ? String(error) : null } : row));
      return [] as [string, string][];
    })
    .finally(() => localModelRequests.delete(key));
  localModelRequests.set(key, req);
  return req;
}
function refreshLocalModels() {
  for (const id of Object.keys(LOCAL_MODEL_COMMANDS)) {
    const path = installed().find(row => row.id === id)?.path;
    if (path) void probeLocalHarnessModels(id, path);
  }
}

/** Map Core-scoped OpenCode IDs (`builtin/fast`, `sandboxed-sh/builtin/smart`) to the user's
 * local OpenCode provider namespace (`orbrouter/builtin/fast`) before spawning locally. */
export function matchLocalOpenCodeModel(raw: string | undefined, models: ReadonlyArray<readonly [string, string]>): string | undefined {
  const clean = raw?.trim();
  if (!clean) return models[0]?.[0];
  if (!models.length) return clean;
  const bare = clean.replace(/^sandboxed-sh\//, "");
  if (models.some(([v]) => v === clean)) return clean;
  if (models.some(([v]) => v === bare)) return bare;
  const matched =
    models.find(([v]) => v === `orbrouter/${bare}`)?.[0] ??
    models.find(([v]) => v.endsWith(`/${bare}`))?.[0] ??
    (bare.startsWith("builtin/") ? models[0]?.[0] : undefined);
  return matched ?? clean;
}

export async function resolveLocalHarnessModel(harness: string, bin: string, model?: string, accountSource?: LocalAccountSource): Promise<string | undefined> {
  // On Core accounts the model is a Core catalog id; Core's router resolves it. A Google AI Ultra
  // plan model is the harness's own provider and runs as chosen.
  if (harness !== "opencode" || accountSource === "core" || isGooglePlanModel(model)) return model;
  let known = installed().find(row => row.id === "opencode")?.models ?? [];
  if (!known.length && bin) {
    known = await Promise.race([
      probeLocalHarnessModels("opencode", bin),
      new Promise<[string, string][]>(resolve => setTimeout(() => resolve([]), 2000)),
    ]);
  }
  return matchLocalOpenCodeModel(model, known);
}

export function refreshLocalAgents(force = false): Promise<ScanRow[]> {
  if (scanPromise) return scanPromise;
  const paths = pathOverrides();
  const key = JSON.stringify(paths);
  if (!force && key === scannedPaths && Date.now() - scannedAt < 60_000) return Promise.resolve(installed());
  setScanning(true);
  scanPromise = (async () => {
    const invoke = desktopInvoke();
    if (!invoke) { setInstalled([]); return []; }
    try {
      const rows = await invoke("local_agents_scan", { request: { overrides: paths } }) as ScanRow[];
      // Older desktop builds tied `installed` to the version probe succeeding.
      // Vibe also checks its bridge interpreter; retain that native preflight result.
      // Preserve previously probed models for unchanged paths while refreshLocalModels re-probes.
      const previous = new Map(installed().map(row => [row.id, row]));
      setInstalled(Array.isArray(rows) ? rows.map(row => {
        const prior = previous.get(row.id);
        const keepProbe = !!prior && prior.path === row.path;
        return {
          ...row,
          installed: !!row.path && (row.id !== "vibe" || row.installed),
          ...(keepProbe && prior.models !== undefined ? { models: prior.models } : {}),
          ...(keepProbe && prior.auth_error !== undefined ? { auth_error: prior.auth_error } : {}),
        };
      }) : []);
      scannedAt = Date.now(); scannedPaths = key;
      refreshLocalModels();
      return installed();
    } catch { return installed(); }
  })().finally(() => { setScanning(false); scanPromise = undefined; });
  return scanPromise;
}

export function installedIds(): string[] {
  return installed().filter((row) => row.installed && row.path).map((row) => row.id);
}

/** Same secret names the backend refuses to materialize. */
export function isSecretPath(rel: string): boolean {
  const lower = rel.replace(/\\/g, "/").toLowerCase();
  const name = lower.split("/").pop() ?? lower;
  if (lower.split("/").some((part) => [".git", ".ssh", ".aws", ".codex", ".claude"].includes(part) || part === ".env" || part.startsWith(".env."))) {
    return true;
  }
  return (
    name === ".env" ||
    name.startsWith(".env.") ||
    name.endsWith(".pem") ||
    name.endsWith(".key") ||
    name === "id_rsa" ||
    name.startsWith("id_rsa.") ||
    name.startsWith("id_ed25519") ||
    name.includes("credentials") ||
    name === "auth.json" ||
    name === "secrets" ||
    name === "secrets.yaml" ||
    name === "secrets.yml" ||
    name === "secrets.json" ||
    name.endsWith(".p12") ||
    name.endsWith(".pfx")
  );
}

export function quotePath(path: string): string {
  return /[\s"]/.test(path) ? `"${path.replace(/"/g, '\\"')}"` : path;
}

/** Replace each written mention with the absolute path that was copied. */
export function rewritePrompt(text: string, replacements: Array<{ raw: string; absolute: string }>): string {
  let out = text;
  for (const row of replacements) {
    if (!row.raw) continue;
    out = out.replace(row.raw, quotePath(row.absolute));
  }
  return out;
}

export interface MaterializeResult {
  prompt: string;
  files: LocalFile[];
  note: string;
}

/**
 * Copy plan for the mentions in `text`. Unknown `@words` stay prose.
 * A secret or unreadable mentioned file refuses the send.
 */
export async function materializeMentions(
  slug: string,
  text: string,
  chips: AttachChip[],
  readFile: (path: string) => Promise<string> = (path) => readProjectFile(slug, path),
  listDir: (path: string) => Promise<Array<{ name: string; kind: string }>> = async (path) => listProjectFiles(slug, path),
): Promise<MaterializeResult> {
  const mentions = scanMentions(text).map(m=>{
    if(m.raw.startsWith('@"'))return m;
    const value=m.value.replace(/[.,;:!?]+$/,"");
    return {...m,value,raw:m.raw.slice(0,m.raw.length-(m.value.length-value.length))};
  });
  const files: LocalFile[] = [];
  const replacements: Array<{ raw: string; absolute: string }> = [];
  const explicitContext = (value: string) => chips.some(c => c.kind === "context" && c.path?.replace(/\/$/, "") === value.replace(/\/$/, ""));
  // Project files and folders are the synced project context. Point the agent
  // at that live replica so what it writes there syncs to the sidebar; a copy
  // under .paloma/attach never came back (mission 49660417 wrote @Context).
  const projectPath = (value: string) => {
    const bare = value.replace(/\/$/, "");
    return chips.some(chip => chip.kind !== "controller" && chip.path?.replace(/\/$/, "") === bare);
  };
  for (const mention of mentions) if (projectPath(mention.value) && isSecretPath(mention.value.replace(/\/$/, ""))) throw new Error(`${mention.value} is not copied. Your draft is kept.`);
  const namespaceContext = (value: string) => value === "context" || value.startsWith("context/");
  const contextMentions = mentions.filter(m => namespaceContext(m.value) || explicitContext(m.value) || projectPath(m.value));
  const required = contextMentions.some(m => namespaceContext(m.value) || explicitContext(m.value));
  if (chips.some(c => c.project && c.project !== slug)) throw new Error("The referenced files belong to another project. Select them again.");
  let contextRoot: string | undefined;
  const contextPaths=new Map<string,string>();
  if (contextMentions.length) {
    const invoke = desktopInvoke();
    if (!invoke && required) throw new Error("Shared context requires the Orb desktop app on this computer.");
    try {
      if (invoke) {
        const result = await invoke("project_context_prepare", {request:{endpoint:getApiUrl(),token:getJwt()??"",project:slug,paths:contextMentions.map(m=>m.value)}}) as {root:string;state:{error?:string};resolved_paths:string[]} | null;
        if(!result||!Array.isArray(result.resolved_paths)||result.resolved_paths.length!==contextMentions.length)throw Error("Restart Orb to load the updated context resolver. Your draft is kept.");
        for (const [index, mention] of contextMentions.entries()) {
          if (explicitContext(mention.value) && result.resolved_paths[index] !== mention.value.replace(/\/$/, "")) throw Error("The referenced path no longer exists. Select it again; your draft is kept.");
        }
        contextRoot=result.root;
        contextMentions.forEach((mention,index)=>contextPaths.set(mention.value.replace(/\/$/,""),result.resolved_paths[index]));
      }
    } catch (error) {
      // Without the live replica, project files are still copied as before.
      if (required) throw error;
    }
  }
  let folderBytes = 0;
  for (const mention of mentions) {
    const bare = mention.value.replace(/\/$/, "");
    if (contextRoot && contextPaths.has(bare)) {
      replacements.push({raw:mention.raw,absolute:`${contextRoot}${contextPaths.get(bare) ? "/"+contextPaths.get(bare) : ""}`});
      continue;
    }
    const chip = chips.find((item) => {
      if (item.kind === "controller") return bare.toLowerCase() === "controller";
      return item.path?.replace(/\/$/, "") === bare;
    });
    if (!chip) continue;
    const path = chip.path ?? "";
    if (isSecretPath(path)) throw new Error(`${path} is not copied. Your draft is kept.`);
    if (chip.kind === "file") {
      let content = "";
      try {
        content = await readFile(path);
      } catch (e) {
        throw new Error(`${path} could not be read. Your draft is kept. ${e instanceof Error ? e.message : ""}`.trim());
      }
      if (content.length > FILE_CAP) throw new Error(`${path} is over the ${FILE_CAP} byte cap. Your draft is kept.`);
      const rel = `.paloma/attach/${path}`;
      files.push({ rel, content });
      replacements.push({ raw: mention.raw, absolute: rel });
      continue;
    }
    const pending: string[] = [path];
    while (pending.length && files.length < 200) {
      const dir = pending.pop()!;
      let entries: Array<{ name: string; kind: string }> = [];
      try {
        entries = await listDir(dir);
      } catch (e) {
        throw new Error(`${dir}/ could not be read. Your draft is kept. ${e instanceof Error ? e.message : ""}`.trim());
      }
      for (const entry of entries) {
        const relPath = `${dir}/${entry.name}`.replace(/^\//, "");
        if (isSecretPath(relPath)) continue;
        if (entry.kind === "dir") pending.push(relPath);
        else {
          if (folderBytes >= FOLDER_CAP) break;
          const content = await readFile(relPath);
          const take = content.slice(0, FOLDER_CAP - folderBytes);
          folderBytes += take.length;
          files.push({ rel: `.paloma/attach/${relPath}`, content: take });
        }
      }
    }
    replacements.push({ raw: mention.raw, absolute: `.paloma/attach/${path}` });
  }
  const prompt = rewritePrompt(text, replacements.map((row) => ({ ...row, absolute: row.absolute.startsWith("/") ? row.absolute : `__ROOT__/${row.absolute}` })));
  return {
    prompt,
    files,
    note: replacements.map((row) => row.absolute).join("\n"),
  };
}

/** Swap the placeholder root for the workspace Tauri created. */
export function bindWorkspace(prompt: string, root: string): string {
  return prompt.replaceAll("__ROOT__", root.replace(/\/$/, ""));
}

/** Validate an explicit host folder before copying attachments or claiming a run. */
export async function localDirectory(path: string): Promise<string> {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Local folders require Orb desktop.");
  return await invoke("local_agents_directory", {path}) as string;
}

export async function localWorkspace(slug: string): Promise<string> {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Local agents run in the Orb desktop app.");
  const path = await invoke("local_agents_workspace", { request: { slug } });
  if (typeof path !== "string" || !path) throw new Error("Could not create the local workspace.");
  return path;
}

export async function writeLocalFiles(root: string, files: LocalFile[]): Promise<void> {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Local agents run in the Orb desktop app.");
  const result = await invoke("local_agents_write", { request: { root, files } }) as {skipped?: string[]; binary_supported?: boolean};
  if (files.some(file => file.encoding === "base64") && !result?.binary_supported) throw new Error("Restart Orb to enable image attachments. Your draft is kept.");
  if (result?.skipped?.length) throw new Error(`Some files could not be attached: ${result.skipped.join(", ")}`);
}

export interface StartLocal {
  service_tier?: import("./api").CodexServiceTier;
  cyber_access?: CyberMode;
  cyber_revision?: string;
  imagePaths?: string[];
  id: string;
  harness: string;
  bin: string;
  cwd: string;
  prompt: string;
  displayPrompt?: string;
  messageId?: string;
  model?: string;
  effort?: string;
  sessionId?: string;
  sharedCwdWith?: string;
  permissionMode?: ClaudePermissionMode;
  worktreeMode?: WorktreeLaunchMode;
  /** New missions only; later turns keep the choice stored in the mission's local binding. */
  accountSource?: LocalAccountSource;
}

const nativeRecoveries = new Map<string, Promise<unknown>>();
const pendingLaunches = new Map<string, Promise<unknown>>();

export async function startLocal(req: StartLocal): Promise<ClientRunReceipt> {
  if (localRunActive(req.id) || launching.has(req.id)) throw new Error("This mission is still running locally. Stop it before sending another message.");
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Local agents run in the Orb desktop app.");
  launching.add(req.id);
  const version=(runVersions.get(req.id) ?? 0)+1;
  runVersions.set(req.id,version);
  recordLocalFailure(req.id, null);
  let launched = false;
  try {
    // Let this window's in-flight reconciliation release its native lock first.
    await nativeRecoveries.get(req.id);
    await import("./localWakeups").then(m=>m.replayLocalWakeupStops());
    const liveBinding = localBinding(req.id);
    const effectiveSource: LocalAccountSource = req.accountSource ?? (liveBinding?.accountSource === "core" ? "core" : "local");
    const effectiveSessionId =
      liveBinding && req.harness === "antigravity" && !liveBinding.sessionId ? undefined : req.sessionId;
    const normalizedModel = await resolveLocalHarnessModel(req.harness, req.bin, req.model, effectiveSource);
    if (normalizedModel && normalizedModel !== req.model) {
      req = { ...req, model: normalizedModel };
      const existingBinding = localBinding(req.id);
      if (existingBinding && existingBinding.model !== normalizedModel) {
        await rememberBinding(req.id, { ...existingBinding, model: normalizedModel });
      }
    }
    if(runVersions.get(req.id)!==version)throw new Error("Local launch rejected: stopped before launch");
    if(req.harness === "codex") {
      const [, selection] = await Promise.all([requireLocalCyber(invoke), getCyber(req.id)]);
      req = {...req,cyber_access:selection.mode,cyber_revision:selection.revision};
      if(runVersions.get(req.id)!==version)throw new Error("Local launch rejected: stopped before launch");
    }
    // Only show "Working on this computer..." once pre-launch checks pass and we actually invoke native launch.
    setRunning((prev) => ({ ...prev, [req.id]: true }));
    setLiveText((prev) => ({ ...prev, [req.id]: "" }));
    setActivities(prev => ({ ...prev, [req.id]: [] }));
    launched = true;
    const launch = invoke("local_run_launch", {
      // The desktop's build lets Core name an outdated desktop (`local_client_outdated`).
      connection: { api_url: getApiUrl(), token: getJwt(), client_build: import.meta.env.VITE_ORB_BUILD ?? "" },
      request: {
        ...req,
        session_id: effectiveSessionId,
        image_paths: req.imagePaths ?? [],
        shared_cwd_with: req.sharedCwdWith,
        ...(req.displayPrompt !== undefined ? { display_prompt: req.displayPrompt } : {}),
        ...(req.messageId ? { message_id: req.messageId } : {}),
        ...(req.permissionMode ? { permission_mode: req.permissionMode } : {}),
        ...(req.worktreeMode ? { worktree_mode: req.worktreeMode } : {}),
        account_source: effectiveSource,
      },
    });
    pendingLaunches.set(req.id,launch);
    const receipt = await launch as ClientRunReceipt;
    rememberClientRunReceipt(req.id, receipt);
    return receipt;
  } catch (e) {
    // An uncertain native start keeps the lease until polling proves it stopped.
    launching.delete(req.id);
    if (launched) await reconcileLocalRun(req.id);
    const msg = e instanceof Error ? e.message : String(e);
    const conflict = classifyConflictError(e);
    const transientNonTerminal = conflict ? conflict.retryable : (/^Local launch deferred:/.test(msg) || /already has non-terminal run|still running locally|starting in another Orb window/i.test(msg));
    if (!transientNonTerminal) {
      if (!launched) {
        const rejected = /^Local launch rejected:/.test(msg) ? e : new Error(`Local launch rejected: ${msg}`);
        recordLocalFailure(req.id, rejected);
        throw rejected;
      }
      recordLocalFailure(req.id, e);
    }
    throw e;
  } finally {
    pendingLaunches.delete(req.id);
    launching.delete(req.id);
  }
}

export interface PollLocal {
  activities?: LocalActivity[];
  text: string;
  done: boolean;
  exit_code?: number | null;
  session_id?: string | null;
  error?: string | null;
  retryable?: boolean;
  resumed: boolean;
  /** Set while the turn has answered and only its background tasks remain (ms since the epoch). */
  waiting_since?: number | null;
}

export async function pollLocal(id: string): Promise<PollLocal> {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Local agents run in the Orb desktop app.");
  return (await invoke("local_agents_poll", { id })) as PollLocal;
}

/** The native runner survives webview reloads; frontend flags do not. */
const reconciling=new Map<string,Promise<void>>();
export function reconcileLocalRun(id:string):Promise<void>{
 const pending=reconciling.get(id);
 if(pending)return pending.then(()=>reconcileRun(id));
 const work=reconcileRun(id).finally(()=>reconciling.delete(id));reconciling.set(id,work);return work;
}
async function reconcileRun(id: string): Promise<void> {
  if (launching.has(id)) return;
  const version=runVersions.get(id);
  try {
    const state = await pollLocal(id);
    if (runVersions.get(id)!==version) return;
    if (!state.done) {
      recordLocalFailure(id, null);
    } else if (state.error || (state.exit_code != null && state.exit_code !== 0)) {
      recordLocalFailure(id, state.error || `Local process exited with code ${state.exit_code}`);
    }
    const wasKnownSettled = Object.hasOwn(running(), id) && running()[id] === false;
    setRunning(prev => ({ ...prev, [id]: !state.done }));
    if(!state.done&&!followers.has(id))void followLocal(id,()=>{}).catch(console.error);
    setLiveText(prev => ({ ...prev, [id]: state.text }));
    setActivities(prev => ({ ...prev, [id]: state.activities ?? [] }));
    if (state.session_id) {
      const binding = localBinding(id);
      if (binding) await rememberBinding(id, { ...binding, sessionId: state.session_id });
    }
    // A finished run kept in orb-locald's memory still needs Core client-run
    // reconciliation if its turn completion did not reach Core.
    if (state.done && localBinding(id) && !launching.has(id) && !followers.has(id) && !wasKnownSettled) {
      try {
        const settled = await nativeRecovery(id);
        if (runVersions.get(id)!==version) return;
        if (settled !== false) window.dispatchEvent(new Event("orb:refresh"));
      } catch (recoveryError) {
        if (runVersions.get(id)===version) {
          recordLocalFailure(id, recoveryError);
          setRunning(prev => {
            if (!Object.hasOwn(prev, id)) return prev;
            const next = { ...prev };
            delete next[id];
            return next;
          });
        }
      }
    }
  } catch (error) {
    // A transport error does not mean the process stopped.
    if (runVersions.get(id)===version && /no local run/i.test(String(error))) {
      const wasKnownSettled = Object.hasOwn(running(), id) && running()[id] === false;
      if (localBinding(id) && !launching.has(id) && !wasKnownSettled) {
        try {
          const settled = await nativeRecovery(id);
          if (runVersions.get(id)!==version) return;
          recordLocalFailure(id, null);
          setRunning(prev => ({ ...prev, [id]: false }));
          if (settled !== false) window.dispatchEvent(new Event("orb:refresh"));
        } catch (recoveryError) {
          // A failed recovery keeps the server fence. Do not mark the local run
          // settled while another window or orphan process still holds it.
          if (runVersions.get(id)===version) {
            recordLocalFailure(id, recoveryError);
            setRunning(prev => {
              if (!Object.hasOwn(prev, id)) return prev;
              const next = { ...prev };
              delete next[id];
              return next;
            });
          }
        }
      } else {
        setRunning(prev => ({ ...prev, [id]: false }));
      }
    }
  }
}

export async function stopLocal(id: string, options: { cancelWakeups?: boolean } = {}): Promise<void> {
  runVersions.set(id,(runVersions.get(id) ?? 0)+1);
  const invoke = desktopInvoke();
  if (invoke) {
    const connection = { api_url: getApiUrl(), token: getJwt() };
    const sameConnection = () => connection.api_url === getApiUrl() && connection.token === getJwt();
    // Persist the fence before stopping: a previously fetched inbox can arrive late.
    const queue = options.cancelWakeups !== false ? await import("./localMessageQueue") : undefined;
    if (!sameConnection()) throw new Error("Connection changed. Stop the mission from its original connection.");
    const cancelToken = await queue?.cancelQueuedWakeups(id);
    const pending=pendingLaunches.get(id);
    await invoke("local_agents_stop", { id });
    // A native command already sent to IPC may enter after the first Stop.
    // Drain that invocation and stop again before acknowledging cancellation.
    if(pending){await pending.catch(()=>{});await invoke("local_agents_stop",{id});}
    // Queue advancement and machine transfer stop a process, not the mission.
    if (queue) {
      let cancelled: { mission: string; token: string }[] = [];
      try {
        const res = await invoke("local_wakeups_cancel", { mission: id, connection, cancelToken }) as { cancelled?: { mission: string; token: string }[] } | undefined;
        if (Array.isArray(res?.cancelled)) cancelled = res.cancelled;
      } catch (error) { if (!/unknown command|command .*not found/i.test(String(error))) throw error; }
      if (cancelled.length && sameConnection()) await queue.confirmWakeupStops(cancelled);
      try {
        const synced = await invoke("local_wakeups_sync", { connection }) as { cancelled?: {mission:string;token:string}[] };
        if (sameConnection() && synced.cancelled?.length) await queue.confirmWakeupStops(synced.cancelled);
      } catch { /* Offline Stop stays fenced until its durable cancellation syncs. */ }
    }
  }
  setRunning((prev) => ({ ...prev, [id]: false }));
}

/** One process subscription per run; all views share its output and completion. */
const followers=new Map<string,{promise:Promise<PollLocal>;listeners:Set<(text:string)=>void>}>();
export function followLocal(id:string,onText:(text:string)=>void):Promise<PollLocal>{
 const existing=followers.get(id);if(existing){existing.listeners.add(onText);onText(localLiveText(id));return existing.promise;}
 const listeners=new Set([onText]);
 const promise=new Promise<PollLocal>((resolve,reject)=>{
  const buffer=bufferedOutput<PollLocal>(text=>{setLiveText(prev=>({...prev,[id]:text}));listeners.forEach(listener=>listener(text));},resolve);
  let stop=()=>{};
  stop=followNative<OutputEvent<PollLocal>&{activities?:LocalActivity[]}>('local_agents',{id},event=>{
   if(event.activities)setActivities(prev=>({...prev,[id]:event.activities!}));
   buffer.receive(event);if(event.state)queueMicrotask(()=>{stop();window.removeEventListener('pagehide',stop);});
  },error=>{buffer.dispose();reject(error);});
  window.addEventListener('pagehide',stop,{once:true});
 }).then(async state=>{
  setActivities(prev=>({...prev,[id]:state.activities??[]}));
  if(state.session_id){const binding=localBinding(id);if(binding)await rememberBinding(id,{...binding,sessionId:state.session_id});}
  if(state.error||(state.exit_code!=null&&state.exit_code!==0)){
   recordLocalFailure(id,state.error||`Local process exited with code ${state.exit_code}`);
  }else{
   recordLocalFailure(id,null);
  }
  setRunning(prev=>({...prev,[id]:false}));return state;
 }).catch(error=>{recordLocalFailure(id,error);throw error;}).finally(()=>{followers.delete(id);window.dispatchEvent(new Event('orb:refresh'));window.dispatchEvent(new Event('orb:queue-wake'));});
 followers.set(id,{promise,listeners});return promise;
}

export async function localSessionGit(cwd: string): Promise<{ repository: string; branch?: string | null } | null> {
  const invoke = desktopInvoke();
  return invoke ? await invoke("local_session_git", { cwd }) as { repository: string; branch?: string | null } | null : null;
}

/** Initial runs have a native-generated identity and a durable synchronization journal. */
export async function startLocalOrigin(request: Omit<StartLocal,"id">, draft: {key:string;title:string;project:string;folder?:string;prompt:string;tags:string[]}): Promise<import("./api").Mission> {
 const invoke=desktopInvoke();if(!invoke)throw new Error("Open Orb desktop to start on this computer.");
 const normalizedModel = await resolveLocalHarnessModel(request.harness, request.bin, request.model, request.accountSource);
 if (normalizedModel && normalizedModel !== request.model) request = { ...request, model: normalizedModel };
 if(request.harness==='codex'){await Promise.all([requireCyberSupport(),requireLocalCyber(invoke)]);}
 await import("./localWakeups").then(m=>m.replayLocalWakeupStops());
 // How other devices name this computer (docs/client-placement-device.md).
 draft={...draft,tags:[...draft.tags,CLIENT_DEVICE_LABEL_TAG+thisComputerLabel()]};
 let mission:import("./api").Mission;
 try{mission=await invoke("local_origin_launch",{request:{...request,id:"",session_id:null,image_paths:request.imagePaths??[],...(request.permissionMode?{permission_mode:request.permissionMode}:{}),...(request.worktreeMode?{worktree_mode:request.worktreeMode}:{}),...(request.accountSource==="core"?{account_source:"core"}:{})},draft,connection:{api_url:getApiUrl(),token:getJwt(),client_build:import.meta.env.VITE_ORB_BUILD ?? ""}}) as import("./api").Mission;}
 catch(error){if(/unknown command|command .*not found/i.test(String(error)))throw new Error("Update Orb desktop to enable local launches with offline support. Your draft is kept.");throw error;}
 // Native launch owns the durable binding, including mode and resumed session.
 // Refresh it instead of replacing it after the first turn or an idempotent replay.
 await refreshLocalBindings();
 await reconcileLocalRun(mission.id);
 return mission;
}

/** Explicit retry must prove the previous native launch is no longer alive. */
export async function recoverLocalLaunch(id: string, sharedCwdWith?: string): Promise<void> {
 const invoke=desktopInvoke();
 if(!invoke)throw new Error("Local agents run in the Orb desktop app.");
 await nativeRecovery(id, sharedCwdWith);
 await reconcileLocalRun(id);
}

function nativeRecovery(id: string, sharedCwdWith?: string): Promise<unknown> {
 const existing=nativeRecoveries.get(id);
 if(existing)return existing;
 const invoke=desktopInvoke();
 if(!invoke)return Promise.reject(new Error("Local agents run in the Orb desktop app."));
 const pending=invoke("local_run_reconcile",{id,sharedCwdWith,connection:{api_url:getApiUrl(),token:getJwt()}}).finally(()=>{nativeRecoveries.delete(id);});
 nativeRecoveries.set(id,pending);
 return pending;
}

/** Sync and expose all project skills before launch; failures keep the draft. */
export async function prepareProjectSkills(project: string, cwd: string, harness: string, bin?: string): Promise<void> {
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Project skills require the Orb desktop app. Your draft is kept.");
  await invoke("project_skills_prepare", {
    request: { endpoint: getApiUrl(), token: getJwt() ?? "", project, paths: [] }, cwd, harness, bin: bin ?? null,
  });
}

export interface PreflightStatus {
  python3_ready: boolean;
  python3_version?: string | null;
  pyyaml_ready: boolean;
  preflight_error?: string | null;
  identity_ready: boolean;
  identity_fingerprint?: string | null;
  identity_updated_at?: number | null;
}

export interface HarnessSkillTarget {
  id: string;
  name: string;
  global_rel: string;
  global_path: string;
  project_rel: string;
  exists: boolean;
  skill_count: number;
  synced_count: number;
  canonical_total: number;
  missing_skills: string[];
  /** Desired skills installed with different content. */
  outdated_skills?: string[];
  /** Orb-managed entries no longer desired; a pruning sync removes them. */
  stale_managed?: string[];
  mcp_supported?: boolean;
  mcp_config_rel?: string | null;
  mcp_synced?: boolean;
}

export interface LocalMcpStatus {
  ready: boolean;
  needs_token: boolean;
  binary_ready: boolean;
  binary_path?: string | null;
  credential_path?: string;
  api_url?: string | null;
  session_id?: string | null;
  role?: string;
  hard_expires_at?: number | null;
  synced_harnesses: string[];
  missing_harnesses: string[];
}

export interface McpSessionPayload {
  api_url: string;
  token: string;
  session_id: string;
  role?: string;
  expires_at?: number;
  hard_expires_at?: number;
}

export interface SkillSourceInfo {
  id: string;
  label: string;
  path: string;
  exists: boolean;
  skill_count: number;
  /** Legacy folders are reported but never synced; import their skills to the Library. */
  legacy?: boolean;
}

export interface SkillSourceRef {
  id: string;
  label: string;
  path?: string | null;
  legacy: boolean;
  hash: string;
  lines: number;
  content?: string | null;
  /** Importable reference files (allowlisted; paths and sizes only). */
  files?: Array<{ rel: string; size: number }>;
}

/** Read selected allowlisted reference files of a legacy skill, for an explicit import. */
export async function readLegacySkillFiles(sourceId: string, name: string, rels: string[]): Promise<Array<{ rel: string; content: string }>> {
  if (!rels.length) return [];
  const invoke = desktopInvoke();
  if (!invoke) throw new Error("Importing legacy skill files requires the Orb desktop app.");
  return (await invoke("local_skill_source_files", { sourceId, name, rels })) as Array<{ rel: string; content: string }>;
}

export interface DiscoveredSkill {
  name: string;
  description?: string | null;
  origin: string;
  source_path?: string | null;
  harnesses: string[];
  managed: boolean;
  content_preview?: string | null;
  sources?: SkillSourceRef[];
  divergent?: boolean;
  desired?: boolean;
  in_library?: boolean;
  legacy_only?: boolean;
  audience?: string[];
  scope?: string | null;
  stale_harnesses?: string[];
  lines?: number;
  /** Orb installed it (marker) but the Library no longer has it; a pruning sync removes it. */
  removed_from_library?: boolean;
  /** The user's own installed copy of a Library skill, differing from the Library. */
  edited_copy?: { harness: string; path: string; content: string } | null;
}

export interface LocalSkillsReport {
  checked_at: number;
  home_dir: string;
  preflight: PreflightStatus;
  mcp?: LocalMcpStatus;
  sources: SkillSourceInfo[];
  harnesses: HarnessSkillTarget[];
  skills: DiscoveredSkill[];
  library_known?: boolean;
}

export interface SyncSkillPayload {
  name: string;
  content: string;
  files?: Array<{ rel: string; content: string; content_base64?: string }>;
  audience?: string[] | null;
  scope?: string | null;
}

export interface SyncSkillsResult {
  synced_skills: number;
  harnesses_updated: number;
  skipped_unmanaged: string[];
  pruned?: string[];
  mcp_synced_harnesses?: string[];
  mcp_error?: string | null;
  report: LocalSkillsReport;
}

async function requireLocalCyber(invoke:NonNullable<ReturnType<typeof desktopInvoke>>){
 try {if(await invoke("local_agents_cyber_capabilities")===2)return;}catch{}
 throw Error("Update Orb desktop before requesting a cyber program on this computer. Your selection was not silently omitted.");
}


export interface InvocableSkill { name: string; description?: string | null; path: string; }

/** Project skills win over global skills. Desktop-only; Core missions use skill delivery. */
export async function localInvocableSkills(cwd: string, harness: string): Promise<InvocableSkill[]> {
 const invoke = tauriInvoke();
 if (!invoke) throw new Error("Local skill discovery requires the Orb desktop app.");
 return await invoke("local_invocable_skills", { cwd, harness }) as InvocableSkill[];
}

export async function localCodexSpeedOptions(model: string): Promise<{tiers: {id: import('./api').CodexServiceTier; available: boolean; reason?: string}[]}> {
 const invoke=desktopInvoke(); if(!invoke)throw new Error('Open Orb desktop to check the local Codex subscription.');
 const cli=await localAgentForLaunch('codex'); if(!cli?.path)throw new Error('Codex is not installed on this computer.');
 return await invoke('local_codex_speed_options',{bin:cli.path,model}) as {tiers: {id: import('./api').CodexServiceTier; available: boolean; reason?: string}[]};
}

export interface CheckpointMeta {
  turn: number;
  ref: string;
  commit: string;
  head_commit: string;
  created_at: number;
}

export interface DiffFileEntry {
  status: string;
  path: string;
  additions: number;
  deletions: number;
}

export interface CheckpointDiffReport {
  from_ref: string;
  to_ref: string;
  files: DiffFileEntry[];
  total_additions: number;
  total_deletions: number;
  raw_diff: string;
  budget_exceeded: boolean;
  filtered_by_author: boolean;
}

export interface WorktreeStatus {
  is_git_repo: boolean;
  repo_root: string;
  current_branch: string;
  is_worktree: boolean;
  is_dirty: boolean;
  repo_busy: boolean;
  decision_word: number;
}

function normalizeCheckpointMeta(raw: Record<string, unknown>): CheckpointMeta {
  return {
    turn: typeof raw.turn === "number" ? raw.turn : typeof raw.turn_index === "number" ? raw.turn_index : 0,
    ref: typeof raw.ref === "string" ? raw.ref : "",
    commit:
      typeof raw.commit === "string" && raw.commit
        ? raw.commit
        : typeof raw.commit_sha === "string"
          ? raw.commit_sha
          : typeof raw.oid === "string"
            ? raw.oid
            : "",
    head_commit:
      typeof raw.head_commit === "string" && raw.head_commit
        ? raw.head_commit
        : typeof raw.head_sha === "string"
          ? raw.head_sha
          : "",
    created_at: typeof raw.created_at === "number" ? raw.created_at : 0,
  };
}

export async function listMissionCheckpoints(missionId: string, cwd?: string): Promise<CheckpointMeta[]> {
  const invoke = desktopInvoke();
  const binding = localBinding(missionId);
  const localDir = binding?.cwd || cwd?.trim();
  if (invoke && (binding || localDir)) {
    const res = await invoke("local_checkpoints_list", { cwd: localDir, mission_id: missionId }) as
      | { checkpoints?: Record<string, unknown>[] }
      | Record<string, unknown>[];
    const items = Array.isArray(res) ? res : Array.isArray(res?.checkpoints) ? res.checkpoints : [];
    return items.map(normalizeCheckpointMeta).filter((cp) => Boolean(cp.ref));
  }
  const res = await api<{ checkpoints?: Record<string, unknown>[] } | Record<string, unknown>[]>(
    `/api/control/missions/${encodeURIComponent(missionId)}/checkpoints`,
  );
  const items = Array.isArray(res) ? res : Array.isArray(res?.checkpoints) ? res.checkpoints : [];
  return items.map(normalizeCheckpointMeta).filter((cp) => Boolean(cp.ref));
}

export async function diffMissionCheckpoints(
  missionId: string,
  opts: { cwd?: string; fromRef?: string; toRef?: string; sinceEpoch?: number } = {},
): Promise<CheckpointDiffReport> {
  const invoke = desktopInvoke();
  const binding = localBinding(missionId);
  const localDir = binding?.cwd || opts.cwd?.trim();
  if (invoke && (binding || localDir)) {
    return await invoke("local_checkpoint_diff", {
      cwd: localDir,
      mission_id: missionId,
      from_ref: opts.fromRef ?? "HEAD",
      to_ref: opts.toRef ?? "",
      since_epoch: opts.sinceEpoch ?? 0,
    }) as CheckpointDiffReport;
  }
  const params = new URLSearchParams();
  if (opts.fromRef) params.set("from_ref", opts.fromRef);
  if (opts.toRef !== undefined) params.set("to_ref", opts.toRef);
  if (opts.sinceEpoch) params.set("since_epoch", String(opts.sinceEpoch));
  const qs = params.toString();
  return await api<CheckpointDiffReport>(
    `/api/control/missions/${encodeURIComponent(missionId)}/checkpoints/diff${qs ? `?${qs}` : ""}`,
  );
}

export async function restoreMissionCheckpoint(missionId: string, ref: string, cwd?: string): Promise<{ ok: boolean; backup_ref?: string }> {
  const invoke = desktopInvoke();
  const binding = localBinding(missionId);
  const localDir = binding?.cwd || cwd?.trim();
  if (invoke && (binding || localDir)) {
    return await invoke("local_checkpoint_restore", { cwd: localDir, mission_id: missionId, ref }) as { ok: boolean; backup_ref?: string };
  }
  return await api<{ ok: boolean; backup_ref?: string }>(
    `/api/control/missions/${encodeURIComponent(missionId)}/checkpoints/restore`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ ref }),
    },
  );
}

export async function inspectMissionWorktree(cwd: string, missionId?: string, preferWorktree = false): Promise<WorktreeStatus | null> {
  const invoke = desktopInvoke();
  if (invoke && cwd.trim()) {
    return await invoke("local_worktree_status", { cwd: cwd.trim(), prefer_worktree: preferWorktree }) as WorktreeStatus;
  }
  if (missionId) {
    return await api<WorktreeStatus>(`/api/control/missions/${encodeURIComponent(missionId)}/worktree`);
  }
  return null;
}

export async function setMissionPermissionMode(missionId: string, mode: ClaudePermissionMode): Promise<void> {
  const invoke = desktopInvoke();
  const binding = localBinding(missionId);
  if (invoke && binding) {
    await invoke("local_permission_mode_set", { id: missionId, mode });
    await rememberBinding(missionId, { ...binding, permissionMode: mode });
    return;
  }
  await api(`/api/control/missions/${encodeURIComponent(missionId)}/permission-mode`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ mode }),
  });
}
