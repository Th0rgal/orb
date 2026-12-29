import { reconcileSend, type SendIntent } from "../sendReconciliation";
import { swallow } from "../log";
import {CodexSpeedPicker} from '../CodexSpeedPicker';
import {
  LocalAccountPicker,
  WorktreeLaunchPicker,
  draftWorktreeMode,
  setDraftWorktreeMode,
} from "../ClaudePermissionPicker";
import { Picker } from "../Picker";
import { Menu } from "../Menu";
import { Popover } from "../Popover";
import { CyberPicker, draftCyber, setDraftCyber } from "../cyberAccess";
import {MentionPicker} from "../MentionPicker";
import { nativeComposerDrop } from "../composerDrop";
import { backgroundUploads, cancelBackgroundUpload, encoded, formatFileSize, HARD_MAX_BYTES, hasNativePicker, pauseBackgroundUpload, pickNativeFiles, pickNativeFolder, grantFolderSources, prepareUploads, resumeBackgroundUpload, softLimitForDestination, startBackgroundUpload, statUploadSource, transferFile, uploadToken, type UploadedFile, type UploadSource } from "../uploads";
import { readComposerDraft, saveComposerDraft } from "../composerDrafts";
import { BATCH_MAX_BYTES, BATCH_MAX_FILES, BATCH_WARN_BYTES, BATCH_WARN_FILES, batchTotals, createFolderUpload, extractUriListEntries, localFolderPath, folderPathFromResults, sourcesFromDataTransfer, splitSources, type FolderUpload } from "../uploadBatch";
const FolderUploadChip = lazy(() => import("./FolderUploadChip").then(m => ({ default: m.FolderUploadChip })));
import { readImagePaste, nextImageReference, IMAGE_COUNT, type DraftImage } from "../imageAttachments";
import { FileReferenceContext } from "../fileReferenceContext";
import { ConfirmDialog } from "../Dialog";
import { ErrorToast, StatusToast } from "../toast";
import { isAutoManagedTarget } from "../machines/nodes";
import { type RemoteSupport } from "../missionLaunch";
import { absorbGoalPrefix, goalDraft, composerModes, filterSlash, slashQuery, modePrompt, ModeChip, type ComposerMode } from "../goal";
import { filterSkills, insertSkill, removeSkill, selectedSkillNames, skillPreview, skillQuery, validateSkillSelection, type SkillChoice } from "../skillSlash";
import { getSkillDelivery } from "../skillsApi";
import { localInvocableSkills, localBinding, localWorkspace, rememberBinding } from "../localAgents";
import { localAccountSource, setLocalAccountSource, type LocalAccountSource } from "../localAccounts";
import { atQuery, browseAttachItems, filterAttach, folderPrefixFromQuery, insertMention, loadAttachItems, mentionedChips, type AttachChip, type AttachItem } from "../attach";
import { hasOverlay } from "../overlayLayer";
const Lightbox = lazy(() => import("../Lightbox").then(m => ({ default: m.Lightbox })));
import { batch, For, Show, Suspense, createMemo, createSignal, createEffect, lazy, on, onCleanup, onMount, untrack, useContext } from "solid-js";
import type { JSX } from "solid-js";
import * as Ic from "../icons";
import { defaultEffortLabel, effortLabel, harnessSupportsEffort, normalizeEffort, supportedEfforts } from "../effort";
const VoiceButton = lazy(() => import("../VoiceButton").then(m => ({ default: m.VoiceButton })));
import { ensureVoiceProbe, insertAtCaret, voiceAvailable } from "../voice";
import { scrollKeeper } from "../mission/scrollPolicy";
import {
  localInstalled,
  refreshLocalAgents,
} from "../localAgents";
import {
  isConnected,
  modelPickerItems,
  shortModelLabel,
  connectionVersion,
  getApiUrl,
} from "../api";

import { harnessChoices, setHarnessPick, effectivePick, refreshHarnessChoices, refreshNodeAntigravityModels, refreshDestinationCatalog } from "../harnessPick";

const MODELS = ["Orb Lorem 4.6 High Fast", "Ipsum 5 Max", "Dolor 4.5 Sonnet", "Auto"];

export const draftLightbox = (images: DraftImage[], resolvedUrls?: Record<string, string | null>) =>
  images.map((image, index) => ({
    src: image.dataUrl || (image.uploadedPath ? resolvedUrls?.[image.uploadedPath] ?? null : null),
    label: image.reference ? `Image #${image.reference}` : `Image ${index + 1}`,
  }));

function OptimisticMessage(p: {draft:{text:string; images:DraftImage[]}}) {
  const [viewing,setViewing]=createSignal<number|null>(null);
  return <div class="optimistic-message" aria-label="Pending message"><div class="user"><Show when={p.draft.images.length}><div class="message-images"><For each={p.draft.images}>{(image,index)=><button type="button" class="message-image" aria-label={`Open image #${image.reference ?? index()+1}`} onClick={()=>setViewing(index())}><img src={image.dataUrl} alt={`Image #${image.reference ?? index()+1}`}/><span>#{image.reference ?? index()+1}</span></button>}</For></div></Show><Show when={viewing()!==null}><Suspense><Lightbox items={draftLightbox(p.draft.images)} index={viewing()!} onClose={()=>setViewing(null)}/></Suspense></Show><span>{skillPreview(p.draft.text)}</span></div><span class="composer-pending-status" role="status">Waiting for confirmation…</span></div>;
}

type DetachedSend = {
  id: ReturnType<typeof crypto.randomUUID>;
  text: string;
  images: DraftImage[];
  mode: ComposerMode | null;
  uploads: UploadedFile[];
};

const draftSignature = (d: {
  text: string;
  images: DraftImage[];
  mode?: ComposerMode | null;
  uploads?: Array<{ path: string }>;
}) =>
  `${d.mode ?? ""}\0${d.text}\0${d.images.map(img => `${img.reference ?? ""}:${img.uploadedPath ?? img.dataUrl.length}`).join(",")}\0${(d.uploads ?? []).map(u => u.path).join(",")}`;
const EMPTY_DRAFT_SIG = draftSignature({ text: "", images: [], mode: null, uploads: [] });
const latestDraftSigByScope = new Map<string, string>();
type AcceptedClearListener = (scope: string, version: number, sigA: string, sigB: string) => void;
const acceptedClearListeners = new Set<AcceptedClearListener>();

export function Composer(p: {
  revision?: { text: string; append?: boolean; images?: DraftImage[] };
  onBtw?: (question: string, images?: DraftImage[], files?: UploadedFile[]) => boolean | Promise<boolean>;
  sideQuestion?: boolean;
  onOpenBtw?: () => void;
  placeholder: string;
  busy: boolean;
  onSend: (t: string, images: DraftImage[], files?: UploadedFile[], id?: ReturnType<typeof crypto.randomUUID>) => void | boolean | "retained" | Promise<void | boolean | "retained">;
  onStop?: () => void;
  keepStopVisible?: boolean;
  launchUnavailable?: string;
  goalUnavailable?: string;
  textOnly?: boolean;
  imagesOnly?: boolean;
  directFileUpload?: boolean;
  controls?: JSX.Element;
  disabled?: boolean;
  autofocus?: boolean;
  tall?: boolean;
  /** Show the harness + model picker (new agents only). */
  picker?: boolean;
  /** Conversation identity; dictation results for another scope are dropped. */
  scope?: string;
  /** False when the enclosing keep-alive conversation slot is hidden. */
  active?: boolean;
  /** Server-confirmed remote support for a harness on the selected machine (new agents only). */
  remoteSupport?: (backend: string) => { state: RemoteSupport; note: string };
  /** When set, the harness menu only lists these ids (This computer). */
  harnessIds?: string[];
  /** Follow-up: the mission's harness. New agent uses the picker. */
  backend?: string;
  onDraft?: (text: string, hasAttachments: boolean, images?: DraftImage[]) => void;
  onSendBusy?: (busy:boolean)=>void;
  onPending?: (draft: {text:string; images:DraftImage[]; stored?:()=>Promise<boolean>; retry?:()=>void; replaces?:DetachedSend["id"]} | null, id?: ReturnType<typeof crypto.randomUUID>) => void;
  onDetachedFailure?: (id: DetachedSend["id"], text: string, images: DraftImage[], retry: () => void, error?: string) => void | "retained";
  onSendError?: (error:string)=>void;
  projectSlug?: string;
  /** Reports what the draft currently mentions; the draft text is the source. */
  onAttachments?: (next: AttachChip[]) => void;
  uploadTarget?: string;
  /** Editing a queued follow-up in place: shows the chip, × cancels. */
  editingQueued?: { key: string; pending?: boolean; onCancel: () => void };
  /** Enter on an empty draft (e.g. send the queued follow-ups now). */
  onEmptySubmit?: () => void;
  /** Right arrow on an empty draft edits the first queued message. */
  onEditFirstQueued?: () => void;
  /** Allow typing and stacking follow-up messages while an earlier send is in flight. */
  allowConcurrentSend?: boolean;
  /** Accessible name of the draft field (defaults to the placeholder). */
  inputLabel?: string;
  /** Title and accessible name of the send button. */
  sendLabel?: string;
  /** With textOnly: keep "+" in place, disabled, explaining why attachments are unavailable. */
  attachDisabledReason?: string;
  workspaceId?: string | null;
  localCwd?: string | null;
  missionId?: string;
}) {
  const [text, setText] = createSignal("");
  const [uploading, setUploading] = createSignal(false);
  const [uploadError, setUploadError] = createSignal<string | null>(null);
  const [pendingLargeUploads, setPendingLargeUploads] = createSignal<Array<{ source: UploadSource; size: number; destination: string }>>([]);
  let uploaded: UploadedFile[] = [];
  const [uploadTick, bumpUploads] = createSignal(0);
  let disposed = false;
  onCleanup(() => { disposed = true; });
  let fileInput!: HTMLInputElement;
  const uploadTarget = () => p.uploadTarget ?? "core";
  const attachmentTarget = () => isAutoManagedTarget(uploadTarget()) ? "core" : uploadTarget();
  const insertUploadedFile = (file: UploadedFile) => {
    uploaded.push(file); bumpUploads(n => n + 1);
    const current = ta ? (ta.selectionStart ?? text().length) : text().length;
    const token = uploadToken(file.path) + " ";
    const next = insertAtCaret(text(), current, ta ? (ta.selectionEnd ?? current) : current, token);
    write(next.value); setCaret(next.caret); ta?.setSelectionRange(next.caret, next.caret);
  };
  const confirmLargeUploads = () => {
    const items = pendingLargeUploads();
    setPendingLargeUploads([]);
    const scopeKey = p.scope ?? "new";
    for (const item of items) {
      startBackgroundUpload({
        source: item.source,
        destination: item.destination,
        totalBytes: item.size,
        confirmedLarge: true,
        scope: scopeKey,
        onComplete: (file) => {
          if (!disposed) insertUploadedFile(file);
        },
      });
    }
  };
  const scopedBgUploads = createMemo(() => {
    const scopeKey = p.scope ?? "new";
    return backgroundUploads().filter((item) => item.scope === scopeKey && (item.state === "uploading" || item.state === "paused" || item.state === "failed"));
  });
  const attachSources = async (sources: UploadSource[]) => {
    if (p.textOnly && p.attachDisabledReason && sources.length) { setUploadError(p.attachDisabledReason); return; }
    if (p.textOnly || p.imagesOnly) return;
    const scope = p.scope;
    const destination = attachmentTarget();
    const softLimit = softLimitForDestination(destination);
    const split = splitSources(sources, destination);
    for (const folder of split.folders) void attachFolder(folder.root, folder.sources, split.skipped);
    sources = split.files;
    if (!sources.length) return;
    setUploading(true); setUploadError(null); setCtx(false); setStaleFiles([]);
    try {
      const largeQueue: Array<{ source: UploadSource; size: number; destination: string }> = [];
      const ready: UploadSource[] = [];
      if (disposed || scope !== p.scope || destination !== attachmentTarget()) return;
      const stats = await Promise.all(sources.map(statUploadSource));
      if (disposed || scope !== p.scope || destination !== attachmentTarget()) return;
      for (let i = 0; i < sources.length; i++) {
        const source = sources[i], stat = stats[i];
        if (stat.size > HARD_MAX_BYTES) {
          throw new Error(`${source.name} (${formatFileSize(stat.size)}) exceeds the 2 GiB maximum.`);
        }
        if (stat.size > softLimit) largeQueue.push({ source, size: stat.size, destination });
        else ready.push(source);
      }
      // Up to four transfers at once; mentions are inserted in the order chosen.
      const results: Array<UploadedFile | Error> = new Array(ready.length);
      let cursor = 0;
      await Promise.all(Array.from({ length: Math.min(4, ready.length) }, async () => {
        while (cursor < ready.length) {
          const index = cursor++;
          results[index] = await transferFile(ready[index], destination).catch(error => error instanceof Error ? error : new Error(String(error)));
        }
      }));
      if (disposed || scope !== p.scope || destination !== attachmentTarget()) return;
      const failures: string[] = [];
      results.forEach((result, index) => { if (result instanceof Error) failures.push(`${ready[index].name}: ${result.message}`); else insertUploadedFile(result); });
      if (failures.length) throw new Error(failures.length === 1 && ready.length === 1 ? failures[0].slice(ready[0].name.length + 2) : failures.join("\n"));
      if (largeQueue.length) {
        setPendingLargeUploads((prev) => [...prev, ...largeQueue]);
      }
    } catch (error) { const message=error instanceof Error ? error.message : String(error);setUploadError(message);p.onSendError?.(message); }
    finally { setUploading(false); }
  };
  // Folder uploads: one chip per folder, one mention once every file landed.
  const [folderUploads, setFolderUploads] = createSignal<FolderUpload[]>([]);
  onCleanup(() => folderUploads().forEach(upload => { upload.cancel(); revokes.get(upload)?.(); }));
  const [pendingFolder, setPendingFolder] = createSignal<{ root: string; files: Array<{ source: UploadSource; size: number }>; skipped: number; destination: string } | null>(null);
  /** Names of attachments whose original file is gone; their mentions were removed from the draft. */
  const [staleFiles, setStaleFiles] = createSignal<string[]>([]);
  const folderBusy = () => folderUploads().some(upload => upload.batch.running);
  const insertFolder = (root: string, path: string, count: number, bytes: number, files: string[], destination: string) =>
    insertUploadedFile({ source: { name: root }, path, destination, connection: connectionVersion(), endpoint: getApiUrl(), folder: { name: root, count, bytes, files } });
  const attachFolder = async (root: string, sources: UploadSource[], skipped: number) => {
    const destination = attachmentTarget();
    if (destination === "side") { setUploadError("Side questions take files, not folders. Attach the files you need."); return; }
    if (sources.length > BATCH_MAX_FILES) { setUploadError(`${root} has more than ${BATCH_MAX_FILES} files. Attach a smaller folder.`); return; }
    if (destination === "local") {
      const path = localFolderPath(sources);
      if (path) { insertFolder(root, path, sources.length, 0, sources.map(source => source.relativePath ?? source.name), destination); return; }
    }
    try {
      const files: Array<{ source: UploadSource; size: number }> = await Promise.all(
        sources.map(async source => ({ source, size: source.size ?? (await statUploadSource(source)).size })),
      );
      const bytes = files.reduce((sum, file) => sum + file.size, 0);
      if (bytes > BATCH_MAX_BYTES) { setUploadError(`${root} is ${formatFileSize(bytes)}; folders can be up to ${formatFileSize(BATCH_MAX_BYTES)}.`); return; }
      const request = { root, files, skipped, destination };
      if (files.length > BATCH_WARN_FILES || bytes > BATCH_WARN_BYTES) setPendingFolder(request);
      else await startFolder(request);
    } catch (error) { setUploadError(error instanceof Error ? error.message : String(error)); }
  };
  const revokes = new Map<FolderUpload, () => void>();
  const startFolder = async (request: { root: string; files: Array<{ source: UploadSource; size: number }>; skipped: number; destination: string }) => {
    const scope = p.scope;
    let revoke: () => void;
    // Only now, after any confirmation, may the desktop read these files.
    try { revoke = await grantFolderSources(request.files.map(file => file.source)); }
    catch (error) { setUploadError(error instanceof Error ? error.message : String(error)); return; }
    if (disposed || scope !== p.scope) { revoke(); return; }
    const upload = createFolderUpload({ ...request, transfer: transferFile });
    revokes.set(upload, revoke);
    setFolderUploads(list => [...list, upload]);
    void runFolder(upload, scope);
  };
  const dropFolder = (upload: FolderUpload) => {
    revokes.get(upload)?.(); revokes.delete(upload);
    setFolderUploads(list => list.filter(item => item !== upload));
  };
  const runFolder = async (upload: FolderUpload, scope = p.scope) => {
    await upload.run();
    if (disposed || scope !== p.scope || upload.batch.cancelled || upload.batch.destination !== attachmentTarget()) return;
    const totals = batchTotals(upload.batch);
    if (totals.failed) return; // The chip offers Retry or Skip.
    finishFolder(upload);
  };
  const finishFolder = (upload: FolderUpload) => {
    const done = upload.batch.files.filter(file => file.state === "done" && file.result);
    dropFolder(upload);
    if (!done.length) return;
    const path = folderPathFromResults(done.map(file => ({ relativePath: file.source.relativePath!, path: file.result!.path })));
    if (path) insertFolder(upload.batch.root, path, done.length, done.reduce((sum, file) => sum + file.size, 0), done.map(file => file.source.relativePath!), upload.batch.destination);
    else for (const file of done) insertUploadedFile(file.result!); // The machine flattened the tree (older node).
  };
  let composerElement:HTMLDivElement|undefined;
  let internalTextareaDrag = false;
  const insertDroppedText = (chunk: string, smartSpacing = false) => {
    if (!chunk || sendingLocked()) return;
    const current = ta ? (ta.selectionStart ?? text().length) : text().length;
    const end = ta ? (ta.selectionEnd ?? current) : current;
    const next = smartSpacing
      ? insertAtCaret(text(), current, end, chunk)
      : (() => {
          const before = text().slice(0, current);
          const after = text().slice(end);
          const head = before + chunk;
          return { value: head + after, caret: head.length };
        })();
    write(next.value);
    setCaret(next.caret);
    if (ta?.isConnected) {
      ta.focus({ preventScroll: true });
      ta.setSelectionRange(next.caret, next.caret);
      resize(true);
    }
  };
  const isAcceptedComposerDrag = (data: DataTransfer | null | undefined): boolean => {
    if (!data) return false;
    const types = Array.from(data.types ?? []);
    if (!types.length) return false;
    if (types.includes("application/x-orb-account-rank") || types.includes("application/x-orb-routing-index")) return false;
    return types.some(t =>
      t === "Files" ||
      t === "application/x-orb-mention" ||
      t === "text/uri-list" ||
      t === "text/html" ||
      t === "text/plain" ||
      t === "text" ||
      t === "URL" ||
      t === "public.file-url",
    );
  };
  onMount(() => {
    const el = composerElement;
    if (!el) return;
    const onSidebarMentionDrop = (event: Event) => {
      const tokens = (event as CustomEvent<{ tokens?: string[] }>).detail?.tokens ?? [];
      if (!tokens.length || p.imagesOnly) return;
      insertDroppedText(tokens.join(" ") + " ", true);
    };
    el.addEventListener("orb:composer-mention-drop", onSidebarMentionDrop);
    onCleanup(() => el.removeEventListener("orb:composer-mention-drop", onSidebarMentionDrop));
  });
  nativeComposerDrop(()=>composerElement, async sources=>{
    if(sendingLocked()||uploading()||readingImages()) { setUploadError("Please wait for the current attachment or message to finish, then drop your files again."); return; }
    if (p.imagesOnly || p.directFileUpload) await attachMixed(sources);
    else await attachSources(sources);
  }, undefined, (droppedText) => {
    insertDroppedText(droppedText, false);
  });
  const attachMixed = async (sources: UploadSource[]) => {
    // Never drop files silently: say why this destination can't take them.
    if (p.textOnly) { if (p.attachDisabledReason && sources.length) setUploadError(p.attachDisabledReason); return; }
    try {
    const scope=p.scope;
    sources=await Promise.all(sources.map(async source=>{
      const mime:Record<string,string>={png:"image/png",jpg:"image/jpeg",jpeg:"image/jpeg",webp:"image/webp",gif:"image/gif"};
      const type=mime[source.name.split('.').at(-1)?.toLowerCase()??''];
      if(!source.file&&source.localPath&&type){
        const bytes=Uint8Array.from(atob(await encoded(source)),c=>c.charCodeAt(0));
        return {...source,file:new File([bytes],source.name,{type})};
      }
      return source;
    }));
    if(disposed||scope!==p.scope)return;
    const pictures = sources.filter(source => source.file?.type.startsWith("image/"));
    if (pictures.length) {
      const clipboard = { files: pictures.map(source=>source.file!), getData:()=>"" };
      await pasteImages({clipboardData:clipboard,preventDefault(){}} as unknown as ClipboardEvent);
    }
    const files = sources.filter(source => !pictures.includes(source));
    if (files.length && !p.imagesOnly) await attachSources(files);
    else if (files.length && p.imagesOnly) setImageError("Use a PNG, JPEG, WebP or GIF image.");
    } catch(error){setUploadError(error instanceof Error?error.message:String(error));}
  };
  const chooseFiles = async () => {
    setCtx(false); setUploadError(null);
    if (p.imagesOnly || p.directFileUpload || !hasNativePicker()) { fileInput.click(); return; }
    const scope = p.scope;
    const selection = uploadTarget();
    try { const files = await pickNativeFiles(); if (!disposed && scope === p.scope && selection === uploadTarget()) await attachMixed(files); }
    catch (error) { setUploadError(error instanceof Error ? error.message : String(error)); }
  };
  let folderInput!: HTMLInputElement;
  const chooseFolder = async () => {
    setCtx(false); setUploadError(null);
    if (!hasNativePicker()) { folderInput.click(); return; }
    const scope = p.scope;
    try { const files = await pickNativeFolder(); if (!disposed && scope === p.scope && files.length) await attachSources(files); }
    catch (error) { setUploadError(error instanceof Error ? error.message : String(error)); }
  };
  const [images, setImages] = createSignal<DraftImage[]>([]);
  const fileResolver = useContext(FileReferenceContext);
  const [resolvedImageUrls, setResolvedImageUrls] = createSignal<Record<string, string | null>>({});
  const imageUrl = (image: DraftImage) => image.dataUrl || (image.uploadedPath ? resolvedImageUrls()[image.uploadedPath] ?? "" : "");
  const ownedBlobUrls = new Set<string>();
  const clearResolvedImageUrls = () => {
    for (const url of ownedBlobUrls) URL.revokeObjectURL(url);
    ownedBlobUrls.clear();
    setResolvedImageUrls({});
  };
  onCleanup(clearResolvedImageUrls);
  createEffect(() => {
    const scope = p.scope;
    const version = connectionVersion();
    const pendingPaths = images()
      .filter(image => image.uploadedPath && !image.dataUrl)
      .map(image => image.uploadedPath!);
    if (!pendingPaths.length || !fileResolver?.loadImage) return;
    const known = untrack(resolvedImageUrls);
    const missing = [...new Set(pendingPaths)].filter(path => !(path in known));
    if (!missing.length) return;
    let cancelled = false;
    for (const path of missing) {
      void Promise.resolve(fileResolver.loadImage(path))
        .then(value => {
          if (cancelled || disposed || scope !== p.scope || version !== connectionVersion()) {
            if (value?.startsWith("blob:")) URL.revokeObjectURL(value);
            return;
          }
          if (value?.startsWith("blob:")) ownedBlobUrls.add(value);
          setResolvedImageUrls(prev => (prev[path] === (value ?? null) ? prev : { ...prev, [path]: value ?? null }));
        })
        .catch(swallow("composer.loadImage"));
    }
    onCleanup(() => { cancelled = true; });
  });
  // Direct uploads (cloud agents) show each file as a removable chip; the
  // draft's token stays the source of truth, as for mentions.
  const fileChips = createMemo(() => { uploadTick(); return [...uploaded]; });
  const removeUploadedFile = (file: UploadedFile) => {
    const token = uploadToken(file.path);
    uploaded = uploaded.filter(item => item !== file); bumpUploads(n => n + 1);
    const value = text().replaceAll(`${token} `, "").replaceAll(token, "");
    write(value); if (ta) { ta.value = value; resize(); }
  };
  const [viewing, setViewing] = createSignal<number | null>(null);
  const [sendingCount, setSendingCount] = createSignal(0);
  const sending = () => sendingCount() > 0;
  // Reserve the ordinary draft until every concurrent send has settled.
  // A queue edit must not take its slot while attachments are being prepared.
  createEffect(() => p.onSendBusy?.(sending()));
  onCleanup(() => p.onSendBusy?.(false));
  const sendingLocked = () => !!p.editingQueued?.pending || (sending() && (!p.allowConcurrentSend || !!p.editingQueued));
  let nextRevision = 0n;
  const [pendingSend, setPendingSend] = createSignal<(SendIntent & {
    text: string; images: DraftImage[]; mode: ComposerMode | null; uploads: UploadedFile[];
  }) | null>(null);
  const [mode, setMode] = createSignal<ComposerMode | null>(null);
  // Once a replacement is started, even deleting it must not resurrect the
  // submitted draft. The pending snapshot owns the slot only until that edit.
  createEffect(() => {
    if (pendingSend() && (text() || images().length || mode() || fileChips().length)) setPendingSend(null);
  });
  const [storedId, setStoredId] = createSignal<string>();
  const backup = () => pendingSend()?.id === storedId() ? null : pendingSend();
  const [draftReady, setDraftReady] = createSignal(false);
  const exitedPendingIntents = new WeakSet<object>();
  let clearedHydratingSigs: Set<string> | null = null;
  let lastSavedScope: string | undefined = p.scope;
  let lastSavedSig = EMPTY_DRAFT_SIG;
  let draftTimer: ReturnType<typeof setTimeout> | undefined;
  let pendingDraftSave: { scope: string; draft: Parameters<typeof saveComposerDraft>[1]; sig: string } | null = null;
  const onAcceptedClear: AcceptedClearListener = (clearedScope, version, sigA, sigB) => {
    if (disposed || clearedScope !== p.scope || version !== connectionVersion() || pendingSend()) return;
    if (!draftReady()) (clearedHydratingSigs ??= new Set()).add(sigA).add(sigB);
    const liveSig = draftSignature({ text: text(), images: images(), mode: mode(), uploads: uploaded });
    if (liveSig !== sigA && liveSig !== sigB) return;
    if (draftTimer !== undefined) { clearTimeout(draftTimer); draftTimer = undefined; }
    pendingDraftSave = null;
    lastSavedScope = clearedScope;
    lastSavedSig = EMPTY_DRAFT_SIG;
    batch(() => {
      uploaded = []; bumpUploads(n => n + 1);
      setText(""); setImages([]); setMode(null);
    });
    if (ta?.isConnected) { ta.value = ""; resize(); }
  };
  acceptedClearListeners.add(onAcceptedClear);
  onCleanup(() => { acceptedClearListeners.delete(onAcceptedClear); });
  const flushDraftSave = () => {
    if (draftTimer !== undefined) {
      clearTimeout(draftTimer);
      draftTimer = undefined;
    }
    if (pendingDraftSave) {
      const { scope, draft, sig } = pendingDraftSave;
      pendingDraftSave = null;
      lastSavedScope = scope;
      lastSavedSig = sig;
      latestDraftSigByScope.set(scope, sig);
      void saveComposerDraft(scope, draft).catch(swallow("composer.saveDraft", { scope }));
    }
  };
  onCleanup(flushDraftSave);
  createEffect(on(() => p.scope, (scope, previous) => {
    if (previous !== undefined && previous !== scope) {
      setPendingSend(null); setText(""); setImages([]); setMode(null); setMultiline(false);
      uploaded = []; bumpUploads(n => n + 1);
      folderUploads().forEach(upload => { upload.cancel(); dropFolder(upload); });
      setPendingFolder(null); setStaleFiles([]);
      if (ta?.isConnected) { ta.value = ""; resize(); }
    }
    lastSavedScope = scope;
    lastSavedSig = EMPTY_DRAFT_SIG;
    clearedHydratingSigs = null;
    setDraftReady(false);
    if (!scope) { setDraftReady(true); return; }
    let current=true;
    onCleanup(() => {
      current=false;
      const activePending = pendingSend();
      if (activePending) exitedPendingIntents.add(activePending);
      if (draftTimer !== undefined) {
        clearTimeout(draftTimer);
        draftTimer = undefined;
      }
      pendingDraftSave = null;
      // A fast close can happen before hydration enables the persistence
      // effect. Flush typed content without clearing an untouched disk draft,
      // and skip redundant IndexedDB writes when switching untouched sessions.
      const closeDraft = {
        text: backup()?.text ?? text(),
        images: backup()?.images ?? images(),
        mode: backup()?.mode ?? mode(),
        uploads: (backup()?.uploads ?? uploaded).map(file => ({ ...file, source: file.source })),
      };
      const closeSig = draftSignature(closeDraft);
      if (
        (draftReady() || closeDraft.text || closeDraft.images.length || closeDraft.mode || closeDraft.uploads.length) &&
        (lastSavedScope !== scope || closeSig !== lastSavedSig)
      ) {
        lastSavedScope = scope;
        lastSavedSig = closeSig;
        latestDraftSigByScope.set(scope, closeSig);
        void saveComposerDraft(scope, closeDraft).catch(swallow("composer.saveDraft", { scope, phase: "close" }));
      }
    });
    void readComposerDraft(scope).then(draft => {
      if (!current) return;
      const hydratedSig = draft
        ? draftSignature({ text: draft.text, images: draft.images, mode: draft.mode ?? null, uploads: draft.uploads })
        : EMPTY_DRAFT_SIG;
      if (clearedHydratingSigs?.has(hydratedSig)) {
        lastSavedScope = scope;
        lastSavedSig = EMPTY_DRAFT_SIG;
        latestDraftSigByScope.set(scope, EMPTY_DRAFT_SIG);
        return;
      }
      lastSavedScope = scope;
      lastSavedSig = hydratedSig;
      if (!pendingSend() && !text() && !images().length && !mode() && !uploaded.length) {
        if (draft && (draft.text || draft.images.length || draft.mode || draft.uploads?.length)) {
          uploaded = (draft.uploads ?? []).map(file => ({...file, connection: file.endpoint === getApiUrl() ? connectionVersion() : -1})); bumpUploads(n => n + 1);
          setText(draft.text);setImages(draft.images);
          if(draft.mode) setMode(draft.mode);
          queueMicrotask(() => { if (current && ta?.isConnected && text() === draft.text) { ta.value=draft.text; resize(); } });
        }
        latestDraftSigByScope.set(scope, lastSavedSig);
      }
    }).catch(swallow("composer.readDraft", { scope })).finally(() => { if (current) setDraftReady(true); });
  }));
  createEffect(() => {
    const scope = p.scope;
    const ready = draftReady();
    const curText = backup()?.text ?? text();
    const curImages = backup()?.images ?? images();
    const curMode = backup()?.mode ?? mode();
    uploadTick();
    if (!scope) return;
    const draft = {
      text: curText,
      images: curImages,
      mode: curMode,
      uploads: (backup()?.uploads ?? uploaded).map((file) => ({ ...file, source: file.source })),
    };
    const sig = draftSignature(draft);
    if (ready || sig !== EMPTY_DRAFT_SIG) latestDraftSigByScope.set(scope, sig);
    if (!ready) return;
    if (lastSavedScope === scope && sig === lastSavedSig) {
      if (draftTimer !== undefined) {
        clearTimeout(draftTimer);
        draftTimer = undefined;
      }
      pendingDraftSave = null;
      return;
    }
    if (!curText && !curImages.length && !curMode && !draft.uploads.length) {
      pendingDraftSave = { scope, draft, sig };
      flushDraftSave();
      return;
    }
    pendingDraftSave = { scope, draft, sig };
    if (draftTimer !== undefined) clearTimeout(draftTimer);
    draftTimer = setTimeout(flushDraftSave, 180);
  });
  const [imageError, setImageError] = createSignal<string | null>(null);
  const [readingImages, setReadingImages] = createSignal(false);
  const pasteImages = async (event: ClipboardEvent) => {
    if (p.textOnly) {
      if (p.attachDisabledReason && Array.from(event.clipboardData?.files ?? []).length) { event.preventDefault(); setImageError(p.attachDisabledReason); }
      return;
    }
    const clipboard = event.clipboardData;
    if (!clipboard) return;
    const files = Array.from(clipboard.files).filter(file => file.type.startsWith("image/"));
    const html = clipboard.getData("text/html");
    const plain = clipboard.getData("text/plain");
    if (!files.length && !/<img\b|data-proton-embedded\s*=/i.test(html)) return;
    event.preventDefault();
    if (readingImages() || sendingLocked()) return;
    setImageError(null);
    const scope = p.scope;
    const original = text(), start = ta.selectionStart, end = ta.selectionEnd;
    setReadingImages(true);
    try {
      const first = nextImageReference(images(), original);
      const next = await readImagePaste(html, plain, files, first);
      if (disposed || scope !== p.scope) return;
      if (images().length + next.images.length > IMAGE_COUNT) throw new Error(`Attach up to ${IMAGE_COUNT} images at a time.`);
      // Do not overwrite edits made while an embedded image was loading.
      if (text() !== original) throw new Error("The draft changed while images loaded. Paste again to insert them at the cursor.");
      const value = original.slice(0, start) + next.text + original.slice(end);
      setImages(previous => [...previous, ...next.images]);
      setText(value); ta.value = value;
      ta.setSelectionRange(start + next.text.length, start + next.text.length);
      resize(true);
      // The text is in; say which images did not come with it.
      if (next.skipped.length) setImageError(next.skipped.length === 1 ? next.skipped[0]
        : `${next.skipped.length} embedded images couldn’t be read; the text was pasted without them. Copy an image itself to attach it.`);
    } catch (e) { if (scope === p.scope) setImageError(e instanceof Error ? e.message : String(e)); }
    finally { setReadingImages(false); }
  };
  createEffect(on(() => p.scope, () => { setImages([]); clearResolvedImageUrls(); setImageError(null); }, {defer:true}));
  // Local voice input (macOS): dictated text lands at the caret, never sends.
  const [voiceActive, setVoiceActive] = createSignal(false);
  ensureVoiceProbe();

  const [slashHi, setSlashHi] = createSignal(0);
  const [model, setModel] = createSignal(MODELS[0]);
  const live = () => isConnected() && harnessChoices(p.uploadTarget).length > 0;
  const [menu, setMenu] = createSignal(false);
  const [ctx, setCtx] = createSignal(false);
  const [which, setWhich] = createSignal<"harness" | "model" | "effort" | null>(null);
  const [slashOff, setSlashOff] = createSignal(false);
  const [skillItems, setSkillItems] = createSignal<SkillChoice[]>([]);
  const [skillCatalogError, setSkillCatalogError] = createSignal<string | null>(null);
  const [atOff, setAtOff] = createSignal(false);
  const [atHi, setAtHi] = createSignal(0);
  const [atItems, setAtItems] = createSignal<AttachItem[]>([]);
  const [caret, setCaret] = createSignal(0);
  let ta!: HTMLTextAreaElement;
  const pick = () => effectivePick(p.uploadTarget);
  const backend = () => p.backend ?? pick()?.backend ?? null;
  // Restored local conversations can open before New Agent or Settings has
  // scanned installed harnesses. Load capabilities for their composer too.
  // Keyed by value: the parent rebuilds these props from each mission refresh,
  // and re-running on identical values refetched catalogs every few seconds.
  const harnessTarget = createMemo(() => p.uploadTarget);
  const projectSlug = createMemo(() => p.projectSlug);
  createEffect(() => {
    if (p.sideQuestion) return;
    const target = harnessTarget();
    connectionVersion();
    const connected = isConnected();
    if (target === "local") {
      void refreshLocalAgents(false);
      // Antigravity on Core accounts offers the models Core's accounts reach.
      if (connected && localAccountSource("antigravity") === "core") void refreshNodeAntigravityModels("core");
    }
    else if (connected && target && target !== "side") void refreshNodeAntigravityModels(target);
  });
  const modes = createMemo(() => p.textOnly || p.imagesOnly || p.sideQuestion ? [] : [...composerModes(backend(), p.uploadTarget === "local" ? !!localInstalled().find(h=>h.id===backend())?.plan_supported : !!p.uploadTarget && !!harnessChoices(p.uploadTarget).find(h=>h.backend.id===backend())?.backend.native_plan).filter(item => item.id !== "goal" || !p.goalUnavailable), ...(p.onBtw && !p.editingQueued ? [{id:"btw" as const, section:"Modes" as const,label:"Side question",title:"Ask without interrupting the agent"}] : [])]);
  const resolvedLocalCwd = () =>
    p.uploadTarget === "local"
      ? p.localCwd?.trim() || (p.missionId ? localBinding(p.missionId)?.cwd : undefined) || ""
      : "";
  const skillCatalogKey = createMemo(() =>
    p.uploadTarget === "local"
      ? JSON.stringify(["local", p.projectSlug, resolvedLocalCwd(), backend()])
      : JSON.stringify(["remote", p.projectSlug, p.workspaceId]),
  );
  createEffect(() => {
    if (p.textOnly || p.imagesOnly || p.sideQuestion) { setSkillItems([]); setSkillCatalogError(null); return; }
    const key = skillCatalogKey();
    const harness = backend();
    let current = true;
    setSkillItems([]); setSkillCatalogError(null);
    onCleanup(() => { current = false; });
    const apply = (skills: SkillChoice[]) => { if (current && key === skillCatalogKey()) { setSkillItems(skills); setSkillCatalogError(null); } };
    const fail = (error: unknown) => { if (current && key === skillCatalogKey()) { setSkillItems([]); setSkillCatalogError(error instanceof Error ? error.message : String(error)); } };
    if (p.uploadTarget === "local") {
      if (!harness) return;
      const explicitCwd = resolvedLocalCwd();
      const cwdPromise = explicitCwd ? Promise.resolve(explicitCwd) : (p.projectSlug ? localWorkspace(p.projectSlug).catch(() => "") : Promise.resolve(""));
      void cwdPromise.then(resolved => resolved ? localInvocableSkills(resolved, harness).then(apply) : undefined).catch(fail);
      return;
    }
    if (!isConnected() || (!p.projectSlug && !p.workspaceId)) return;
    void getSkillDelivery(p.projectSlug ?? "", p.workspaceId ?? undefined).then(plan => apply(plan.skills)).catch(fail);
  });
  const availableSkills = createMemo(() => new Set(skillItems().map(skill => skill.name)));
  const selectedSkills = createMemo(() => selectedSkillNames(text(), availableSkills()));
  const slash = createMemo(() => {
    if (voiceActive() || slashOff()) return null;
    const q = skillQuery(text(), caret());
    if (!q.open) {
      if (mode()) return null;
      const legacy = slashQuery(text());
      if (!legacy.open) return null;
      const items = filterSlash(modes(), legacy.query);
      return items.length ? { query: legacy.query, start: 0, items, skills: [] as SkillChoice[] } : null;
    }
    const items = !mode() && q.start === 0 ? filterSlash(modes(), q.query) : [];
    const skills = filterSkills(skillItems(), q.query, selectedSkills());
    return items.length || skills.length || skillCatalogError() ? { ...q, items, skills } : null;
  });
  const [ctxFolder, setCtxFolder] = createSignal("");
  const atSource = createMemo<AttachItem[]>(() => {
    return [...(p.sideQuestion || mode() === "btw" ? [{ id: "btw:conversation", kind: "context" as const, section: "Context" as const, path: "conversation", label: "conversation · Latest agent conversation" }] : []), ...(isConnected() ? atItems() : [])];
  });
  const at = createMemo(() => {
    if (p.textOnly || p.imagesOnly || voiceActive() || atOff() || slash()) return null;
    const q = atQuery(text(), caret());
    if (!q.open) return null;
    const source = atSource();
    const items = filterAttach(source, q.query);
    const folder = folderPrefixFromQuery(source, q.query) ?? "";
    return items.length ? { query: q.query, items, folder } : null;
  });
  const setAtFolder = (folder: string) => {
    const q = atQuery(text(), caret());
    if (!q.open || q.start < 0) return;
    const token = folder ? `@${folder.replace(/\/+$/, "")}/` : "@";
    const next = `${text().slice(0, q.start)}${token}${text().slice(caret())}`;
    const nextCaret = q.start + token.length;
    write(next);
    setAtOff(false);
    ta.focus();
    ta.setSelectionRange(nextCaret, nextCaret);
    setCaret(nextCaret);
  };
  createEffect(() => {
    const menu = slash();
    const count = menu ? menu.items.length + menu.skills.length : 0;
    setSlashHi(i => count ? Math.min(i, count - 1) : 0);
  });
  createEffect(() => {
    at();
    setAtHi(0);
  });
  let attachmentLoad: Promise<void> = Promise.resolve();
  createEffect(() => {
    const slug = projectSlug();
    if (!slug || !isConnected()) {
      setAtItems([]);
      return;
    }
    let current = true;
    setAtItems([]);
    onCleanup(() => { current = false; });
    const reloadAttachments=(force = false)=>{attachmentLoad = (force ? loadAttachItems(slug, true) : loadAttachItems(slug)).then(items => { if (current) setAtItems(items); }).catch(() => { if (current) setAtItems([]); });};
    const imported=(event:Event)=>{if((event as CustomEvent).detail?.slug===slug)reloadAttachments(true);};
    reloadAttachments();window.addEventListener('orb:context-imported',imported);onCleanup(()=>window.removeEventListener('orb:context-imported',imported));
  });
  /** What the current draft refers to, resolved against this project's files. */
  const mentioned = createMemo(() => mentionedChips(text(), atItems()));
  const mentionedIds = createMemo(() => new Set(mentioned().map(c => c.id)));
  createEffect(() => p.onAttachments?.(mentioned()));
  const [multiline, setMultiline] = createSignal(false);
  // Measuring scrollHeight forces a synchronous layout of the whole window on
  // every keystroke; with a long transcript that made typing lag per letter.
  // Single-line drafts are decided with canvas text metrics instead.
  let measureCtx: CanvasRenderingContext2D | null | undefined;
  let compactWidth = 0;
  const fitsOneLine = (value: string) => {
    if (!compactWidth) return false;
    measureCtx ??= document.createElement("canvas").getContext("2d");
    if (!measureCtx) return false;
    measureCtx.font = getComputedStyle(ta).font;
    return measureCtx.measureText(value).width < compactWidth - 24;
  };
  const SCROLL_THUMB_HOLD_MS = 900;
  let trackEl: HTMLDivElement | undefined;
  let thumbEl: HTMLSpanElement | undefined;
  let thumbDragging = false;
  let cancelThumbDrag: (() => void) | null = null;
  let suppressFocusClickUntil = 0;
  let thumbPtr: { x: number; y: number } | null = null;
  let scrollVisibleUntil = 0;
  let thumbHideTimer: ReturnType<typeof setTimeout> | undefined;
  let lastScrollTop = 0;
  const thumbMetrics = () => {
    const ch = ta?.clientHeight ?? 0, sh = ta?.scrollHeight ?? 0;
    if (!thumbEl || !trackEl || !composerElement || ch <= 0 || sh <= ch + 1) return null;
    const baseTop = ta.offsetParent === composerElement ? ta.offsetTop : ta.getBoundingClientRect().top - composerElement.getBoundingClientRect().top;
    const track = Math.max(0, ch - 4), h = Math.min(track, Math.max(24, Math.round((track * ch) / sh)));
    return { baseTop, ch, track, h, range: sh - ch, travel: Math.max(0, track - h) };
  };
  const updateThumbState = () => {
    if (!thumbEl || !composerElement || !ta) return;
    if (trackEl?.hidden || thumbEl.hidden) {
      thumbEl.classList.remove("visible", "hovered");
      return;
    }
    if (thumbDragging) {
      thumbEl.classList.add("visible", "hovered");
      return;
    }
    let nearEdge = false;
    let inExpandZone = false;
    if (thumbPtr) {
      const cr = composerElement.getBoundingClientRect();
      const tr = ta.getBoundingClientRect();
      const inY = thumbPtr.y >= Math.min(cr.top, tr.top) - 4 && thumbPtr.y <= tr.bottom + 6;
      if (inY && thumbPtr.x <= cr.right + 2) {
        nearEdge = thumbPtr.x >= cr.right - 48;
        inExpandZone = thumbPtr.x >= cr.right - 22;
      }
    }
    const activeScroll = Date.now() < scrollVisibleUntil;
    thumbEl.classList.toggle("visible", nearEdge || inExpandZone || activeScroll);
    thumbEl.classList.toggle("hovered", inExpandZone);
  };
  const scheduleThumbAutoHide = () => {
    if (thumbHideTimer !== undefined) clearTimeout(thumbHideTimer);
    const remaining = scrollVisibleUntil - Date.now();
    if (remaining <= 0) {
      thumbHideTimer = undefined;
      updateThumbState();
      return;
    }
    thumbHideTimer = setTimeout(scheduleThumbAutoHide, remaining + 8);
  };
  const revealThumbOnScroll = () => {
    scrollVisibleUntil = Date.now() + SCROLL_THUMB_HOLD_MS;
    scheduleThumbAutoHide();
  };
  const hideThumbImmediate = () => {
    if (trackEl) trackEl.hidden = true;
    if (thumbEl) {
      thumbEl.hidden = true;
      thumbEl.classList.remove("visible", "hovered");
    }
  };
  const syncThumb = () => {
    const m = thumbMetrics();
    if (!m) {
      hideThumbImmediate();
      return;
    }
    const y = 2 + (m.range > 0 ? m.travel * Math.max(0, Math.min(1, ta.scrollTop / m.range)) : 0);
    trackEl!.hidden = false;
    trackEl!.style.top = `${m.baseTop}px`;
    trackEl!.style.height = `${m.ch}px`;
    thumbEl!.hidden = false;
    thumbEl!.style.height = `${m.h}px`;
    thumbEl!.style.transform = `translateY(${Math.round(y * 2) / 2}px)`;
    updateThumbState();
  };
  const onTextareaScroll = () => {
    const curTop = ta?.scrollTop ?? 0;
    if (Math.abs(curTop - lastScrollTop) > 0.25) {
      lastScrollTop = curTop;
      revealThumbOnScroll();
    }
    syncThumb();
  };
  const startThumbDrag = (e: PointerEvent) => {
    const m = thumbMetrics(), el = thumbEl, trEl = trackEl;
    if (thumbDragging || e.button !== 0 || !m || !el || !trEl || m.travel <= 0) return;
    e.preventDefault(); e.stopPropagation();
    const pid = e.pointerId;
    const trRect = trEl.getBoundingClientRect();
    const curThumbTop = trRect.top + 2 + (m.range > 0 ? m.travel * Math.max(0, Math.min(1, ta.scrollTop / m.range)) : 0);
    const hitThumb = e.clientY >= curThumbTop - 2 && e.clientY <= curThumbTop + m.h + 2;
    const grabFraction = hitThumb ? Math.max(0, Math.min(1, (e.clientY - curThumbTop) / m.h)) : 0.5;
    if (!hitThumb) {
      const jumpTravel = Math.max(0, Math.min(m.travel, e.clientY - (trRect.top + 2) - m.h * 0.5));
      ta.scrollTop = (jumpTravel / m.travel) * m.range;
      lastScrollTop = ta.scrollTop;
      revealThumbOnScroll();
      syncThumb();
    }
    thumbDragging = true;
    suppressFocusClickUntil = performance.now() + 400;
    thumbPtr = e.pointerType === "touch" ? null : { x: e.clientX, y: e.clientY };
    trEl.setPointerCapture?.(pid);
    el.classList.add("dragging", "visible", "hovered");
    const finishDrag = () => {
      if (!thumbDragging) return;
      thumbDragging = false;
      cancelThumbDrag = null;
      suppressFocusClickUntil = performance.now() + 250;
      el.classList.remove("dragging");
      if (trEl.hasPointerCapture?.(pid)) trEl.releasePointerCapture(pid);
      toggle(false);
      updateThumbState();
    };
    cancelThumbDrag = finishDrag;
    const onMove = (ev: PointerEvent) => {
      if (ev.pointerId !== pid) return;
      const nextPtr = ev.pointerType === "touch" ? null : { x: ev.clientX, y: ev.clientY };
      if (ev.buttons !== undefined && (ev.buttons & 1) === 0) {
        thumbPtr = nextPtr;
        finishDrag();
        return;
      }
      thumbPtr = nextPtr;
      const cur = thumbMetrics();
      if (!cur || !trackEl || cur.travel <= 0) return;
      const curRect = trackEl.getBoundingClientRect();
      const grab = grabFraction * cur.h;
      const travelPos = Math.max(0, Math.min(cur.travel, ev.clientY - (curRect.top + 2) - grab));
      ta.scrollTop = (travelPos / cur.travel) * cur.range;
      lastScrollTop = ta.scrollTop;
      revealThumbOnScroll();
      syncThumb();
    };
    const toggle = (on: boolean) => (["pointermove", "pointerup", "pointercancel"] as const).forEach((k, i) => window[on ? "addEventListener" : "removeEventListener"](k, (i ? onUp : onMove) as EventListener, true));
    const onUp = (ev: PointerEvent) => {
      if (ev.pointerId !== pid) return;
      thumbPtr = ev.pointerType === "touch" ? null : { x: ev.clientX, y: ev.clientY };
      finishDrag();
    };
    toggle(true);
  };
  createEffect(on([images, selectedSkills], () => queueMicrotask(syncThumb), { defer: true }));
  let wasHidden = false;
  onMount(() => {
    const onDocPointerMove = (e: PointerEvent) => {
      if (e.pointerType === "touch") {
        if (thumbPtr) { thumbPtr = null; updateThumbState(); }
        return;
      }
      const x = e.clientX;
      const y = e.clientY;
      if (thumbPtr && thumbPtr.x === x && thumbPtr.y === y) return;
      thumbPtr = { x, y };
      if (!thumbDragging && (!trackEl || trackEl.hidden)) return;
      updateThumbState();
    };
    const clearThumbPointer = () => {
      if (!thumbPtr) return;
      thumbPtr = null;
      if (!trackEl || trackEl.hidden) return;
      updateThumbState();
    };
    const onWindowBlur = () => {
      cancelThumbDrag?.();
      scrollVisibleUntil = 0;
      if (thumbHideTimer !== undefined) { clearTimeout(thumbHideTimer); thumbHideTimer = undefined; }
      thumbPtr = null;
      if (!trackEl || trackEl.hidden) return;
      updateThumbState();
    };
    const onDocOut = (e: PointerEvent) => {
      if (!e.relatedTarget && !thumbDragging) clearThumbPointer();
    };
    const toggleDoc = (on: boolean) => {
      const fn = on ? "addEventListener" : "removeEventListener";
      document[fn]("pointermove", onDocPointerMove as EventListener, true);
      document[fn]("pointerout", onDocOut as EventListener);
      window[fn]("blur", onWindowBlur);
      window[fn]("resize", updateThumbState);
    };
    toggleDoc(true);
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(([entry]) => {
      const width = entry.contentRect.width;
      if (width <= 0) { wasHidden = true; hideThumbImmediate(); return; }
      if (!multiline()) compactWidth = width;
      if (wasHidden) { wasHidden = false; if (ta.value) resize(false); }
      syncThumb();
    });
    observer?.observe(ta);
    onCleanup(() => {
      cancelThumbDrag?.();
      if (thumbHideTimer !== undefined) clearTimeout(thumbHideTimer);
      observer?.disconnect();
      toggleDoc(false);
    });
  });
  const resize = (followCaret = false) => {
    const composer = ta.closest<HTMLElement>(".composer");
    if (!composer) return;
    // Canvas metrics decide most single-line drafts without touching layout.
    const value = text();
    if (!multiline() && !p.tall && !images().length && !value.includes("\n") && fitsOneLine(value)) {
      ta.style.height = "";
      lastScrollTop = 0;
      scrollVisibleUntil = 0;
      hideThumbImmediate();
      return;
    }
    const val = ta.value;
    // Fast path for empty or short single-line compact inputs that cannot wrap:
    // skip collapsing and re-measuring the DOM box on every keystroke.
    const style = getComputedStyle(ta);
    const singleLineHeight = parseFloat(style.lineHeight) + parseFloat(style.paddingTop) + parseFloat(style.paddingBottom);
    if (!multiline() && !val.includes("\n") && val.length <= 32 && ta.scrollHeight <= singleLineHeight + 1) {
      composer.classList.toggle("tall", Boolean(p.tall || images().length));
      ta.style.height = "";
      lastScrollTop = 0;
      scrollVisibleUntil = 0;
      hideThumbImmediate();
      return;
    }
    // Measuring collapses the textarea: hold the composer's box so the
    // transcript above is not resized (and its scroll clamped), and keep the
    // caret line in view afterwards when actively editing at the end.
    const follow = followCaret && document.activeElement === ta && ta.selectionEnd === val.length;
    const top = ta.scrollTop;
    composer.style.minHeight = `${composer.offsetHeight}px`;
    // Always decide from the compact width. Measuring the current layout makes
    // wrapped text alternate between narrow/compact and wide/tall on each key.
    composer.classList.remove("tall");
    ta.style.height = "0px";
    ta.style.minHeight = "0";
    const wrapped = val.includes("\n") || ta.scrollHeight > singleLineHeight + 1;
    setMultiline(wrapped);
    composer.classList.toggle("tall", Boolean(p.tall || images().length || wrapped));
    // Compact drafts return to their intrinsic single-line height, including
    // after a soft wrap; retaining a measured height leaves the controls below the text.
    // Never commit a 0px inline height when hidden (`display: none`); the observer above
    // re-measures once the container becomes visible.
    ta.style.height = wrapped && ta.scrollHeight > 0 ? Math.min(ta.scrollHeight, 220) + "px" : "";
    ta.style.minHeight = "";
    composer.style.minHeight = "";
    ta.scrollTop = follow ? ta.scrollHeight : top;
    if (Math.abs(ta.scrollTop - lastScrollTop) > 0.25) {
      lastScrollTop = ta.scrollTop;
      if (follow) revealThumbOnScroll();
    }
    syncThumb();
  };

  createEffect(() => {
    const revision = p.revision;
    if (revision) {
      setMode(null);
      if (revision.images !== undefined) {
        setImages(revision.append ? current => [...current, ...revision.images!] : revision.images);
      }
      setText(current => {
        const next = revision.append && current ? `${current}\n\n${revision.text}` : revision.text;
        ta.value = next;
        return next;
      });
      queueMicrotask(() => { resize(true); ta?.focus(); });
    }
  });
  const draftOf = (visible: string, m = mode()) => modePrompt(m, visible);
  // Report every change, including restored drafts and revisions, not only typing.
  createEffect(on([text, mode, images, fileChips], ([visible, m, attachedImages, files]) =>
    p.onDraft?.(draftOf(visible, m), attachedImages.length > 0 || files.length > 0, attachedImages)));
  const write = (visible: string) => {
    if (ta && ta.value !== visible) ta.value = visible;
    setText(visible);
    resize(true);
  };
  const enterMode = (next: ComposerMode, visible: string) => {
    setMode(next);
    write(visible);
    ta.focus();
  };
  const clearMode = () => {
    setMode(null);
    ta.focus();
  };
  const pickSlash = (item: { id: ComposerMode }) => enterMode(item.id, "");
  const pickSkill = (skill: SkillChoice) => {
    const next = insertSkill(text(), caret(), skill.name);
    write(next.text);
    setSlashOff(true);
    ta.focus();
    ta.setSelectionRange(next.caret, next.caret);
    setCaret(next.caret);
  };
  const clearSkill = (name: string) => {
    const next = removeSkill(text(), name);
    write(next);
    ta.focus();
    ta.setSelectionRange(next.length, next.length);
    setCaret(next.length);
  };
  /**
   * Write the chosen attachment into the sentence at the point `@` was typed.
   *
   * The mention is the reference: there is no separate list to keep in step, so
   * editing the text is editing the attachments, and the agent reads the same
   * words the user wrote.
   */
  const pickAttach = (item: AttachItem) => {
    const next = insertMention(text(), caret(), item);
    write(next.text);
    setAtOff(true);
    setCtx(false);
    setCtxFolder("");
    ta.focus();
    ta.setSelectionRange(next.caret, next.caret);
    setCaret(next.caret);
  };
  const sendWarning = () => p.launchUnavailable || ((mode() === "goal" || goalDraft(text()).kind !== "none") ? p.goalUnavailable : undefined);
  const send = async (replay?: DetachedSend) => {
    if (replay ? !!p.editingQueued : (sendWarning() || p.editingQueued?.pending)) return;
    // A direct upload stays attached even if its token was edited out of the draft.
    const missingTokens = p.directFileUpload ? uploaded.map(file => uploadToken(file.path)).filter(token => !text().includes(token)) : [];
    const original = replay ? replay.text : missingTokens.length ? `${text().trimEnd()}${text().trim() ? "\n\n" : ""}${missingTokens.join(" ")}` : text();
    const sentImages = replay?.images ?? images();
    const originalMode = replay ? replay.mode : mode();
    const originalUploads = replay?.uploads ?? uploaded;
    let payload = draftOf(original, originalMode);
    if (!payload && !sentImages.length && p.onEmptySubmit && !p.disabled && !sending()) { p.onEmptySubmit(); return; }
    if (p.disabled || (!payload && !sentImages.length) || sendingLocked() || uploading() || readingImages()) return;
    if (folderBusy()) { setUploadError("Wait for the folder upload to finish, or cancel it. Your draft is kept."); return; }
    const skillError = validateSkillSelection(payload, backend(), availableSkills());
    if (skillError) { setUploadError(`${skillError}. Your draft is kept.`); return; }
    if (!p.textOnly && !p.imagesOnly && (originalMode === "plan" || /^\/plan(?:\s|$)/.test(payload)) && !modes().some(m => m.id === "plan")) {
      setUploadError("Plan mode is not supported by this harness on this machine. Your draft is kept.");
      return;
    }
    const sideMode = !p.editingQueued && !p.textOnly && !p.imagesOnly && (originalMode === "btw" || /^\/btw(?:\s|$)/.test(payload));
    if (sideMode && !p.onBtw) { setUploadError("Side questions require an existing conversation."); return; }
    if (sideMode && !payload.replace(/^\/btw\s*/, "").trim() && !images().length && !uploaded.length) { setMode(null); p.onOpenBtw?.(); return; }
    const draftScope = p.scope;
    const editKey = p.editingQueued?.key;
    const project = p.projectSlug;
    const destination = attachmentTarget();
    const id = crypto.randomUUID();
    const version = connectionVersion();
    const intent = { id, scope: JSON.stringify([version, draftScope]), revision: ++nextRevision,
      text: original, images: sentImages, mode: originalMode, uploads: originalUploads };
    const preSendSig = replay ? draftSignature(intent) : draftSignature({ text: text(), images: images(), mode: mode(), uploads: uploaded });
    const intentSig = draftSignature(intent);
    const currentScope = () => !disposed && draftScope === p.scope && version === connectionVersion();
    if (!sideMode) {
      const stored = async () => {
        // The journal now owns the immutable payload. Do not recover its
        // old editor backup as a new user-authored draft after a crash.
        if (pendingSend() !== intent || !draftScope) return true;
        if (!currentScope()) return false;
        if (draftTimer !== undefined) clearTimeout(draftTimer);
        draftTimer = undefined;
        pendingDraftSave = null;
        lastSavedScope = draftScope;
        lastSavedSig = EMPTY_DRAFT_SIG;
        latestDraftSigByScope.set(draftScope, EMPTY_DRAFT_SIG);
        setStoredId(id);
        await saveComposerDraft(draftScope, {text:"", images:[]});
        return true;
      };
      const draft = { text: payload, images: sentImages, retry: () => {
        if (!currentScope() || sending() || text() || images().length || uploaded.length || mode()) return;
        uploaded = originalUploads; bumpUploads(n => n + 1);
        setText(original); setImages(sentImages); setMode(originalMode); void send();
      } };
      if (p.missionId) p.onPending?.({ ...draft, stored, ...(replay && { replaces: replay.id }) }, id);
      else p.onPending?.(draft);
    }
    if (!replay && draftScope) latestDraftSigByScope.set(draftScope, intentSig);
    batch(() => {
      setSendingCount(c => c + 1);
      if (replay) return;
      uploaded = []; bumpUploads(n => n + 1);
      setText(""); setImages([]); setMode(null);
      setPendingSend(intent);
    });
    if (!replay) { ta.value=""; resize(); }
    let accepted = false, retained = false;
    let failure: string | undefined;
    // What a failed send puts back; an unavailable attachment drops only its own mention.
    let restoreText = original, restoreUploads = originalUploads;
    try {
      if (/@\S/.test(original)) await attachmentLoad;
      if (project !== p.projectSlug || !currentScope() || destination !== attachmentTarget()) return;
      const resolved = (p.textOnly || p.imagesOnly) ? {text: original, files: [], unavailable: []} : await prepareUploads(original, originalUploads, destination);
      if (project !== p.projectSlug || !currentScope() || destination !== attachmentTarget()) return;
      if (resolved.unavailable.length) {
        // Keep the draft and every other attachment; let the user re-attach or just send again.
        restoreText = resolved.text; restoreUploads = resolved.files;
        setStaleFiles(resolved.unavailable.map(file => file.folder ? `${file.source.name}/` : file.source.name));
        return;
      }
      // Attachment preparation can outlive an edit, even on the same row.
      if (editKey !== p.editingQueued?.key || (editKey && pendingSend() !== intent)) return;
      payload = draftOf(resolved.text, originalMode);
      p.onAttachments?.(mentionedChips(resolved.text,[...atItems(), ...resolved.files.filter(file => file.destination.startsWith("context:")).map(file => ({id:`upload:${file.path}`,kind:"context" as const,label:file.source.name,path:file.path,project:file.destination.slice("context:".length),section:"Files" as const}))]));
      const outcome = sideMode
        ? await p.onBtw!(payload.replace(/^\/btw\s*/, "").trim() || "Please look at the attachments.", sentImages, resolved.files)
        : p.missionId && !p.sideQuestion
        ? await p.onSend(payload || "Please look at the attached images.", sentImages, undefined, id)
        : await (p.sideQuestion ? p.onSend(payload || "Please look at the attached images.", sentImages, resolved.files) : p.onSend(payload || "Please look at the attached images.", sentImages));
      // Only a per-attempt acknowledgement can transfer retry ownership.
      retained = outcome === "retained";
      accepted = outcome !== false && !retained;
      const liveInScope = currentScope();
      const liveSig = liveInScope ? draftSignature({ text: text(), images: images(), mode: mode(), uploads: uploaded }) : "";
      const roundTripped = liveInScope && exitedPendingIntents.has(intent) && (liveSig === intentSig || liveSig === preSendSig);
      const shouldClearAccepted =
        accepted &&
        version === connectionVersion() &&
        (liveInScope
          ? reconcileSend(intent, "pending", { kind: "confirmed", key: intent }, pendingSend() ?? undefined).clear || roundTripped
          : exitedPendingIntents.has(intent));
      if (shouldClearAccepted) {
        if (liveInScope) {
          if (sideMode) p.onAttachments?.([]);
          setUploadError(null);
          if (draftTimer !== undefined) { clearTimeout(draftTimer); draftTimer = undefined; }
          pendingDraftSave = null;
          if (lastSavedScope === draftScope) lastSavedSig = EMPTY_DRAFT_SIG;
          setPendingSend(null);
          if (roundTripped) {
            batch(() => { uploaded = []; bumpUploads(n => n + 1); setText(""); setImages([]); setMode(null); });
            if (ta?.isConnected) { ta.value = ""; resize(); }
          }
        }
        const curSig = draftScope ? latestDraftSigByScope.get(draftScope) : undefined;
        if (draftScope && (liveInScope || !curSig || curSig === EMPTY_DRAFT_SIG || curSig === intentSig || curSig === preSendSig)) {
          latestDraftSigByScope.set(draftScope, EMPTY_DRAFT_SIG);
          if (!liveInScope) {
            for (const listener of acceptedClearListeners) listener(draftScope, version, intentSig, preSendSig);
          }
          await saveComposerDraft(draftScope, { text: "", images: [] }).catch(swallow("composer.clearDraft", { scope: draftScope }));
        }
      }
    } catch (error) {
      failure = error instanceof Error ? error.message : String(error);
    } finally {
      setSendingCount(c => Math.max(0, c - 1));
      if (!accepted && !retained && currentScope() && editKey === p.editingQueued?.key && pendingSend() === intent) {
        // Publish one restored draft. An intermediate empty upload list
        // would notify onDraft before goal mode returns and clear its error.
        batch(() => {
          uploaded = restoreUploads; bumpUploads(n => n + 1);
          setMode(originalMode); setText(restoreText); setImages(sentImages);
        });
        ta.value=restoreText;resize();
      }
      else if (!accepted && !retained && !sideMode && !editKey && currentScope() && !p.editingQueued &&
          project === p.projectSlug && destination === attachmentTarget()) {
        // A later edit owns the editor. Retry the refused or never-dispatched
        // snapshot with a fresh ID without ever assigning it to the editor.
        const owner = p.onDetachedFailure?.(id, draftOf(restoreText, originalMode), sentImages, () => {
          if (currentScope() && project === p.projectSlug && destination === attachmentTarget()) {
            void send({ ...intent, text: restoreText, uploads: restoreUploads });
          }
        }, failure);
        if (owner === "retained") failure = undefined;
      }
      if (failure !== undefined && currentScope()) {
        if (p.onSendError) p.onSendError(failure);
        else setUploadError(failure);
      }
      if (pendingSend() === intent) setPendingSend(null);
      if (!accepted && !sideMode) {
        if (p.missionId) p.onPending?.(null, id);
        else p.onPending?.(null);
      }
      // The launch preview hides the composer. Restore visibility before focus.
      if (!accepted && draftScope === p.scope && ta.isConnected) ta.focus();
    }
  };
  const insertDictation = (t: string) => {
    const cur = ta.value;
    const { value, caret } = insertAtCaret(cur, ta.selectionStart ?? cur.length, ta.selectionEnd ?? cur.length, t);
    write(value);
    ta.setSelectionRange(caret, caret);
    ta.focus();
  };
  onMount(() => p.autofocus && ta.focus());
  const close = () => {
    setMenu(false);
    setCtx(false);
    setCtxFolder("");
    setWhich(null);
    if (slash()) setSlashOff(true);
    if (atQuery(text(), caret()).open) setAtOff(true);
  };
  const onEsc = (e: KeyboardEvent) => {
    if (e.defaultPrevented || e.isComposing || hasOverlay() || ta?.closest("[hidden]")) return;
    // Dismiss a pending mention query too: its file catalog can arrive
    // after Escape and must not reopen the picker over the next Enter.
    if (p.active === false) return;
    if (e.key === "Escape" && (menu() || ctx() || which() || slash() || atQuery(text(), caret()).open)) {
      e.stopPropagation();
      close();
      return;
    }
    if (e.key === "Escape" && p.editingQueued) {
      e.preventDefault();
      e.stopPropagation();
      p.editingQueued.onCancel();
    }
  };
  const onComposerWheel = (e: WheelEvent) => {
    if (e.ctrlKey || !ta) return;
    if (
      e.target instanceof Element &&
      e.target !== ta &&
      e.target.closest('.model-menu, .na-menu-list, .slash-menu, .ctx-panel, [role="listbox"], [role="dialog"]')
    ) {
      return;
    }
    const dy =
      e.deltaMode === 1
        ? e.deltaY * 20
        : e.deltaMode === 2
          ? e.deltaY * Math.max(40, ta.clientHeight)
          : e.deltaY;
    // Stamp WPE's scroll cache onto `ta` before `preventDefault()` returns early in `__orbWpeScroll`
    // so trackpad kinetic coasting (`lk = true` after finger lift) stays locked on `ta` instead of
    // snapping back to a previously scrolled `.scroll` transcript.
    const wpeWindow = window as {
      __orbWpeScroll?: unknown;
      __orbWpeScrollCache?: {
        x: number;
        y: number;
        t: number;
        el: Element | null;
        sc: Element | null;
        ct: boolean;
        ax: number;
      };
    };
    const wpeCache = wpeWindow.__orbWpeScrollCache;
    if (wpeCache) {
      wpeCache.x = e.clientX;
      wpeCache.y = e.clientY;
      wpeCache.t = performance.now();
      wpeCache.el = ta;
      wpeCache.sc = ta;
      wpeCache.ct = true;
      wpeCache.ax = 1;
    }
    if (ta.scrollHeight <= ta.clientHeight + 1) {
      e.preventDefault();
      e.stopPropagation();
      return;
    }
    const atTop = ta.scrollTop <= 0 && dy < 0;
    const atBottom = ta.scrollTop + ta.clientHeight >= ta.scrollHeight - 0.5 && dy > 0;
    const isWpeSyntheticWheel = !e.isTrusted && Boolean(wpeCache || wpeWindow.__orbWpeScroll);
    if (isWpeSyntheticWheel || e.target !== ta) {
      e.preventDefault();
      e.stopPropagation();
      const prevTop = ta.scrollTop;
      if (!atTop && !atBottom && dy !== 0) {
        if (typeof ta.scrollBy === "function") ta.scrollBy({ top: dy, behavior: "instant" });
        else ta.scrollTop = Math.max(0, Math.min(ta.scrollHeight - ta.clientHeight, ta.scrollTop + dy));
      } else if (atBottom && ta.scrollTop < ta.scrollHeight - ta.clientHeight) {
        ta.scrollTop = ta.scrollHeight - ta.clientHeight;
      } else if (atTop && ta.scrollTop > 0) {
        ta.scrollTop = 0;
      }
      if (Math.abs(ta.scrollTop - prevTop) > 0.01) {
        lastScrollTop = ta.scrollTop;
        revealThumbOnScroll();
      }
      syncThumb();
      return;
    }
    if (atTop || atBottom) {
      e.preventDefault();
    }
    e.stopPropagation();
  };
  onMount(() => {
    window.addEventListener("keydown", onEsc, true);
    composerElement?.addEventListener("wheel", onComposerWheel, { passive: false });
  });
  onCleanup(() => {
    window.removeEventListener("keydown", onEsc, true);
    composerElement?.removeEventListener("wheel", onComposerWheel);
  });
  const plusItems = createMemo(() => {
    const raw: AttachItem[] = isConnected() ? atItems() : [];
    return browseAttachItems(raw, ctxFolder());
  });
  const plus = (
    <div class="plus-wrap" onPointerDown={(e) => e.stopPropagation()}>
      <input ref={fileInput} type="file" accept={p.imagesOnly ? "image/png,image/jpeg,image/webp,image/gif" : undefined} multiple hidden aria-label={p.imagesOnly ? "Choose images" : "Choose files or images"} onChange={(event) => { const files = Array.from(event.currentTarget.files ?? []); event.currentTarget.value = ""; void attachMixed(files.map(file => ({ name: file.name, file }))); }} />
      <input ref={folderInput} type="file" multiple hidden aria-label="Choose a folder" {...{ webkitdirectory: "" }} onChange={(event) => { const files = Array.from(event.currentTarget.files ?? []); event.currentTarget.value = ""; void attachSources(files.map(file => ({ name: file.name, file, relativePath: file.webkitRelativePath || undefined }))); }} />
      <button class="plus" title={p.imagesOnly ? "Attach image" : p.directFileUpload ? "Attach file or image" : "Add context"} aria-label={p.imagesOnly ? "Attach image" : p.directFileUpload ? "Attach file or image" : undefined} disabled={uploading() || sendingLocked()} onClick={() => { if (p.imagesOnly || p.directFileUpload) void chooseFiles(); else { const next = !ctx(); setCtx(next); if (!next) setCtxFolder(""); } }}>
        <Ic.PlusIcon size={14} />
      </button>
      <Show when={ctx() && !p.imagesOnly && !p.directFileUpload}>
        <Menu label="Add context" class="plus-menu slash-menu" width={340} onClose={() => setCtx(false)}>
          <Show when={ctxFolder()} fallback={<><button class="menu-item" onClick={chooseFiles}><span class="menu-ico"><Ic.FileIcon size={14} /></span><span class="slash-item-label">Upload file or image…</span></button><button class="menu-item" onClick={chooseFolder}><span class="menu-ico"><Ic.FolderIcon size={14} /></span><span class="slash-item-label">Upload folder…</span></button></>}>
            <div class="slash-folder-bar">
              <button type="button" class="menu-item slash-back" onClick={() => { const cur = ctxFolder(); const slashIdx = cur.lastIndexOf("/"); setCtxFolder(slashIdx >= 0 ? cur.slice(0, slashIdx) : ""); }}>
                <span class="menu-ico"><Ic.ArrowLeft size={14} /></span>
                <span class="slash-item-label">{ctxFolder()}/</span>
              </button>
              <button type="button" class="slash-attach-folder" title={`Attach @${ctxFolder()}/`} onClick={() => {
                const f = ctxFolder();
                const existing = atItems().find((it) => it.section === "Folders" && (it.path ?? "").replace(/\/$/, "").toLowerCase() === f.toLowerCase());
                pickAttach(existing ?? { id: `folder:${f}`, kind: "folder", section: "Folders", path: f, label: `${f}/` });
              }}>Attach</button>
            </div>
          </Show>
          <For each={["Folders", "Files"] as const}>{(sec) => (
            <Show when={plusItems().some((i) => i.section === sec)}>
              <div class="slash-head">{sec}</div>
              <For each={plusItems().filter((i) => i.section === sec)}>{(it) => {
                const isFolder = sec === "Folders";
                const display = () => ctxFolder() && it.label.toLowerCase().startsWith(`${ctxFolder().toLowerCase()}/`) ? it.label.slice(ctxFolder().length + 1) : it.label;
                return (
                  <button class={`menu-item ${mentionedIds().has(it.id) ? "on" : ""}`} title={it.path ?? it.label} onClick={() => isFolder ? setCtxFolder((it.path ?? it.label).replace(/\/$/, "")) : (p.onAttachments && pickAttach(it))}>
                    <span class="menu-ico">{isFolder ? <Ic.FolderIcon size={14} /> : <Ic.FileIcon size={14} />}</span>
                    <span class="slash-item-label">{display()}</span>
                    <span class="menu-attachment-mark" aria-hidden="true">{mentionedIds().has(it.id) ? "✓" : ""}</span>
                    <Show when={isFolder}><span class="slash-chevron"><Ic.ChevronRight size={12} /></span></Show>
                  </button>
                );
              }}</For>
            </Show>
          )}</For>
        </Menu>
      </Show>
    </div>
  );
  // Two pickers, Cursor-style: harness first (Claude Code, Codex, …), then
  // the model that harness can run. Changing the harness resets the model.
  const choice = () => harnessChoices(p.uploadTarget).find((c) => c.backend.id === pick()?.backend);
  const modelLabel = () => {
    const m = choice()?.models.find((x) => x.value === pick()?.model);
    return m ? shortModelLabel(m.label) : (pick()?.model || "Model");
  };
  const modelBtn = (
    <Show when={p.picker !== false}>
      <div class="picks" onPointerDown={(e) => e.stopPropagation()}>
        <Show
          when={live()}
          fallback={
            <div class="model-wrap">
              <button class="model" onClick={() => setMenu(!menu())}>
                <span class="model-label">{model()}</span> <Ic.ChevronDown size={12} />
              </button>
              <Show when={menu()}>
                <Picker label="Models" searchable={false} selected={model()} items={MODELS.map(m => ({id:m,label:m}))}
                  onClose={() => setMenu(false)} onSelect={m => {setModel(m);setMenu(false);}}/>
              </Show>
            </div>
          }
        >
          <div class="model-wrap">
            <button class={`model ${which() === "harness" ? "on" : ""}`} title="Harness" onClick={() => {
              const opening = which() !== "harness";
              setWhich(opening ? "harness" : null);
              // Discover newly installed CLIs without recreating the composer.
              if (opening && p.harnessIds) void refreshLocalAgents(false);
              if (opening && isConnected()) {
                void refreshHarnessChoices();
                refreshDestinationCatalog(p.uploadTarget ?? "core");
              }
            }}>
              <span class="model-label">{choice()?.backend.name ?? "Harness"}</span> <Ic.ChevronDown size={12} />
            </button>
            <Show when={which() === "harness"}>
              <Picker label="Harness" searchable={false} selected={pick()?.backend}
                emptyLabel={p.harnessIds ? "No local agent CLIs found on PATH (install claude, codex, pi, opencode, agy, grok, or vibe-acp)" : undefined}
                items={harnessChoices(p.uploadTarget)
                  .filter(c => !p.harnessIds || p.harnessIds.includes(c.backend.id))
                  .map(({backend, models}) => {
                    const count = modelPickerItems(models, backend.id).length;
                    return {id: backend.id, label: backend.name,
                      description: p.remoteSupport?.(backend.id).note || `${count} model${count === 1 ? "" : "s"}`};
                  })}
                onClose={() => setWhich(null)} onSelect={id => {
                  const c = harnessChoices(p.uploadTarget).find(c => c.backend.id === id);
                  if (c && id !== pick()?.backend) {
                    const effort = normalizeEffort(pick()?.effort, id);
                    const firstModel = modelPickerItems(c.models, id)[0]?.id ?? c.models[0]?.value ?? "";
                    setHarnessPick({backend:id,model:firstModel,...(effort ? {effort} : {})});
                  }
                  setWhich(null);
                }}/>

            </Show>
          </div>
          <span class="picks-sep">·</span>
          <div class="model-wrap">
            <button class={`model ${which() === "model" ? "on" : ""}`} title={modelLabel()} onClick={() => {
              const opening = which() !== "model";
              setWhich(opening ? "model" : null);
              if (opening && isConnected()) void refreshHarnessChoices();
            }}>
              <span class="model-label">{modelLabel()}</span> <Ic.ChevronDown size={12} />
            </button>
            <Show when={which() === "model"}>
              <Picker label="Models" searchLabel="Search models" selected={pick()?.model}
                items={modelPickerItems(choice()?.models ?? [], choice()?.backend.id ?? "")}
                onClose={() => setWhich(null)} onSelect={value => {
                  const backend = choice()!.backend.id;
                  const effort = normalizeEffort(pick()?.effort, backend);
                  setHarnessPick({...pick()!,backend,model:value,...(effort ? {effort} : {})});setWhich(null);
                }}/>

            </Show>
          </div>
          <Show when={p.uploadTarget === "local" && (!p.missionId || !!localBinding(p.missionId))}>
            <LocalAccountPicker
              harness={pick()?.backend}
              value={p.missionId ? (localBinding(p.missionId)?.accountSource === "core" ? "core" : "local") : undefined}
              coreAccount={p.missionId ? localBinding(p.missionId)?.coreAccount : undefined}
              onSelectSource={p.missionId ? ((source: LocalAccountSource) => {
                const curBind = localBinding(p.missionId!);
                if (!curBind) return;
                const nextBind = { ...curBind };
                if (source === "core") nextBind.accountSource = "core";
                else { delete nextBind.accountSource; delete nextBind.coreAccount; }
                if (nextBind.harness === "antigravity") delete nextBind.sessionId;
                setLocalAccountSource(curBind.harness, source);
                void rememberBinding(p.missionId!, nextBind);
              }) : undefined}
              onChange={() => {
                // The model list follows the account source (Core's catalog or this computer's CLI).
                const cur = pick(); const c = choice();
                if (cur && c && !c.models.some(m => m.value === cur.model)) {
                  const first = modelPickerItems(c.models, c.backend.id)[0]?.id ?? c.models[0]?.value;
                  if (first) setHarnessPick({...cur, model: first});
                }
              }}
            />
          </Show>
          {/* Effort, after harness and model. Only rendered for a harness the
              core actually accepts an effort for — everything else has
              model_effort forced to null server-side. */}
          <Show when={harnessSupportsEffort(pick()?.backend)}>
            <span class="picks-sep">·</span>
            <div class="model-wrap">
              <button
                class={`model ${which() === "effort" ? "on" : ""}`}
                title="Reasoning effort"
                aria-label={`Reasoning effort: ${effortLabel(pick()?.effort,pick()?.backend,pick()?.model)}`}
                onClick={() => setWhich(which() === "effort" ? null : "effort")}
              >
                <span class="model-label">{effortLabel(pick()?.effort,pick()?.backend,pick()?.model)}</span> <Ic.ChevronDown size={12} />
              </button>
              <Show when={which() === "effort"}>
                <Picker label="Reasoning effort" searchable={false} selected={pick()?.effort ?? ""}
                  items={[{id:"",label:defaultEffortLabel(pick()?.backend,pick()?.model)},...supportedEfforts(pick()?.backend).map(e => ({id:e,label:effortLabel(e)}))]}
                  onClose={() => setWhich(null)} onSelect={value => {
                    const cur = pick()!; const effort = normalizeEffort(value, cur.backend);
                    setHarnessPick({...cur,backend:cur.backend,model:cur.model,...(effort ? {effort} : {})});setWhich(null);
                  }}/>

              </Show>
            </div>
          </Show>
          <Show when={pick()?.backend === "codex"}>
            <span class="picks-sep">·</span><CodexSpeedPicker model={pick()?.model??""} value={pick()?.service_tier??"standard"} local={p.uploadTarget==="local"} onChange={tier=>setHarnessPick({...pick()!,service_tier:tier})}/>
            <span class="picks-sep">·</span><CyberPicker value={draftCyber()} model={pick()?.model??""} goal={mode()==="goal"||/^\s*\/goal(?:\s|$)/.test(text())} remote={!!p.uploadTarget&&p.uploadTarget!=="core"&&p.uploadTarget!=="local"} onChange={setDraftCyber}/>
          </Show>
          <Show when={!p.missionId && p.localCwd?.trim()}>
            <WorktreeLaunchPicker cwd={p.localCwd} value={draftWorktreeMode()} onChange={setDraftWorktreeMode} />
          </Show>
        </Show>
      </div>
    </Show>
  );
  // Cursor keeps the microphone mounted while a turn is streaming; Stop sits
  // beside it. A draft still sends — the backend queues it for the next turn.
  // Send and Stop can occupy the same spot on successive clicks. They are
  // different DOM targets, so the browser may report detail=1 for both.
  let sideClick: {time: number; x: number; y: number} | undefined;
  const clickSend = (event: MouseEvent) => {
    sideClick = p.sideQuestion && !p.busy && event.detail > 0
      ? {time: event.timeStamp, x: event.clientX, y: event.clientY} : undefined;
    void send();
  };
  const clickStop = (event: MouseEvent) => {
    const last = sideClick;
    sideClick = undefined;
    if (last && event.detail > 0 && event.timeStamp - last.time < 400 &&
        Math.hypot(event.clientX - last.x, event.clientY - last.y) <= 6) return;
    p.onStop?.();
  };
  const sendBtn = (
    <div class="send-slot">
      <Show when={(text().trim() || images().length) && !slash() && !voiceActive()}>
        <button class="send" disabled={p.disabled || !!sendWarning() || uploading() || sendingLocked() || readingImages()} onClick={clickSend} aria-label={p.sendLabel} title={mode()==="btw" ? "Ask side question" : p.busy ? "Queue for next turn" : p.sendLabel ?? "Send"}>
          <Ic.ArrowUpIcon size={14} />
        </button>
      </Show>
      <Show when={(p.busy || p.keepStopVisible) && p.onStop}>
        <button class="send stop" disabled={p.disabled} onClick={clickStop} title="Stop">
          <Ic.StopIcon size={14} />
        </button>
      </Show>
    </div>
  );
  const voice = (
    <Show when={voiceAvailable()}>
      <Suspense>
        <div class="voice-slot" onPointerDown={(e) => e.stopPropagation()}>
          <VoiceButton scope={p.scope} active={p.active} onText={insertDictation} onActive={setVoiceActive} />
        </div>
      </Suspense>
    </Show>
  );
  const atMenu=<Show when={at()}>{s=><MentionPicker anchor={ta} onClose={() => setAtOff(true)} items={s().items} index={atHi()} highlight={setAtHi} pick={pickAttach} folder={s().folder || undefined} onBack={()=>{const cur=s().folder;const idx=cur.lastIndexOf("/");setAtFolder(idx>=0?cur.slice(0,idx):"");}} onOpenFolder={setAtFolder}/>}</Show>;
  const slashMenu = (
    <Show when={slash()}>
      {(s) => (
        <Popover role="listbox" label="Commands" class="slash-menu" anchor={ta} placement="top-start" width={340} trap={false} onClose={() => setSlashOff(true)}>
          <Show when={s().items.length}><div class="slash-head">Modes</div></Show>
          <For each={s().items}>
            {(it, i) => (
              <button
                type="button"
                role="option"
                aria-selected={slashHi() === i()}
                class={`menu-item ${slashHi() === i() ? "on" : ""}`}
                title={it.title}
                onMouseEnter={() => setSlashHi(i())}
                onClick={() => pickSlash(it)}
              >
                <span class="menu-ico"><Ic.TargetIcon size={14} /></span>
                {it.label}
              </button>
            )}
          </For>
          <Show when={s().skills.length || skillCatalogError()}><div class="slash-head">Skills</div></Show>
          <Show when={skillCatalogError()}><div class="slash-empty" role="alert">{skillCatalogError()}</div></Show>
          <For each={s().skills}>
            {(skill, i) => {
              const index = () => s().items.length + i();
              return (
                <button type="button" role="option" aria-selected={slashHi() === index()} class={`menu-item ${slashHi() === index() ? "on" : ""}`} title={skill.description ?? skill.name} onMouseEnter={() => setSlashHi(index())} onClick={() => pickSkill(skill)}>
                  <span class="menu-ico"><Ic.SkillsIcon size={14} /></span>
                  <span class="slash-item-copy"><span class="slash-item-label">{skill.name}</span><Show when={skill.description}><span class="slash-item-detail">{skill.description}</span></Show></span>
                </button>
              );
            }}
          </For>
        </Popover>
      )}
    </Show>
  );
  return (<>
    <Show when={!p.onPending && pendingSend()}>{pending=><OptimisticMessage draft={pending()} />}</Show>
    <div ref={composerElement} class={`composer ${p.tall || images().length || multiline() ? "tall" : ""} ${voiceActive() ? "voice-on" : ""} ${mode() || p.editingQueued ? "has-mode" : ""} ${selectedSkills().length ? "has-skills" : ""}`} data-mode={mode() ?? ""} data-orb-accepts-mentions={!p.imagesOnly ? "true" : undefined}
      onPointerLeave={() => { if (!thumbDragging && thumbPtr) { thumbPtr = null; updateThumbState(); } }}
      onDragEnter={e => {
        if (!isAcceptedComposerDrag(e.dataTransfer)) return;
        if (internalTextareaDrag && e.target === ta) return;
        e.currentTarget.classList.add("drop-active");
      }}
      onDragOver={e => {
        if (!isAcceptedComposerDrag(e.dataTransfer)) return;
        if (internalTextareaDrag && e.target === ta) return;
        e.preventDefault();
        e.stopPropagation();
        if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
        e.currentTarget.classList.add("drop-active");
      }}
      onDragLeave={e => {
        if (!e.currentTarget.contains(e.relatedTarget as Node)) e.currentTarget.classList.remove("drop-active");
      }}
      onDrop={e => {
        e.currentTarget.classList.remove("drop-active");
        const data = e.dataTransfer;
        if (!data || !isAcceptedComposerDrag(data)) return;
        if (internalTextareaDrag && e.target === ta) {
          internalTextareaDrag = false;
          return;
        }
        internalTextareaDrag = false;
        e.preventDefault();
        e.stopPropagation();
        if (sendingLocked() || uploading() || readingImages()) {
          setUploadError("Please wait for the current attachment or message to finish, then drop again.");
          return;
        }
        const mention = typeof data.getData === "function" ? data.getData("application/x-orb-mention").trim() : "";
        if (mention) {
          if (p.imagesOnly) { setImageError("Use a PNG, JPEG, WebP or GIF image."); return; }
          insertDroppedText(mention + " ", true);
          return;
        }
        const html = typeof data.getData === "function" ? data.getData("text/html") : "";
        const rawUriList = typeof data.getData === "function" ? data.getData("text/uri-list") : "";
        const plainFromData = typeof data.getData === "function" ? data.getData("text/plain") : "";
        const droppedOutsideTextarea = e.target !== ta;
        void sourcesFromDataTransfer(data).then(async sources => {
          if (sources.length) {
            if (sources.some(source => source.relativePath)) await attachSources(sources);
            else await attachMixed(sources);
            return;
          }
          const { urls } = extractUriListEntries(rawUriList);
          const plain = plainFromData || urls.join("\n");
          if (!p.textOnly && /<img\b|data-proton-embedded\s*=/i.test(html)) {
            const syntheticClipboard = {
              files: [] as unknown as FileList,
              getData: (fmt: string) => (fmt === "text/html" ? html : fmt === "text/plain" ? plain : ""),
            };
            await pasteImages({ clipboardData: syntheticClipboard, preventDefault() {} } as unknown as ClipboardEvent);
            return;
          }
          if (plain) {
            const needsSmartSpace = droppedOutsideTextarea && text().length > 0 && !/\s$/.test(text()) && !/^\s/.test(plain);
            insertDroppedText(plain, needsSmartSpace);
          }
        }).catch(error => setUploadError(error instanceof Error ? error.message : String(error)));
      }}
      onClick={e => {
        if (voiceActive() || thumbDragging || performance.now() < suppressFocusClickUntil) return;
        if (e.target instanceof Element && e.target.closest(".composer-scroll-track, .composer-scroll-thumb")) return;
        if (document.activeElement !== ta) {
          const prevTop = ta.scrollTop;
          ta.focus({ preventScroll: true });
          ta.scrollTop = prevTop;
        }
      }}>
      <Show when={!p.textOnly} fallback={<Show when={p.attachDisabledReason}>{reason => <div class="plus-wrap" title={reason()}><button class="plus" type="button" disabled aria-label="Attach file or image" aria-description={reason()} title={reason()}><Ic.PlusIcon size={14} /></button></div>}</Show>}>{plus}</Show>
      {slashMenu}
      {atMenu}
      <Show when={uploading()}><div class="composer-upload-status" role="status">Attaching file…</div></Show>
      <Show when={pendingLargeUploads().length > 0}>
        <ConfirmDialog
          title={`Upload large file${pendingLargeUploads().length > 1 ? "s" : ""} in background?`}
          description={`${pendingLargeUploads().map((item) => `${item.source.name} (${formatFileSize(item.size)})`).join(", ")} exceed${pendingLargeUploads().length === 1 ? "s" : ""} the standard limit (${formatFileSize(softLimitForDestination(attachmentTarget()))}). Upload in the background with resumable chunks?`}
          action="Upload in background"
          destructive={false}
          onConfirm={confirmLargeUploads}
          onClose={() => setPendingLargeUploads([])}
        />
      </Show>
      <Show when={scopedBgUploads().length > 0}>
        <div class="composer-bg-uploads" role="status" aria-live="polite" onClick={(e) => e.stopPropagation()}>
          <For each={scopedBgUploads()}>{(item) => {
            const pct = () => item.totalBytes > 0 ? Math.min(100, Math.round((item.uploadedBytes / item.totalBytes) * 100)) : 0;
            return (
              <div class={`composer-bg-upload-row ${item.state === "failed" ? "error" : item.state}`}>
                <span class="composer-bg-upload-name" title={item.name}>{item.name}</span>
                <span class="composer-bg-upload-meta">
                  {item.state === "paused"
                    ? `Paused · ${pct()}%`
                    : item.state === "failed"
                      ? `Interrupted (${pct()}%)${item.error ? ` — ${item.error}` : ""}`
                      : `${pct()}% · ${formatFileSize(item.uploadedBytes)} / ${formatFileSize(item.totalBytes)}${item.speedBps > 0 ? ` · ${formatFileSize(item.speedBps)}/s` : ""}`}
                </span>
                <div class="composer-bg-upload-actions">
                  <Show when={item.state === "uploading"}>
                    <button type="button" class="bg-upload-btn" onClick={() => pauseBackgroundUpload(item.id)}>Pause</button>
                  </Show>
                  <Show when={item.state === "paused" || item.state === "failed"}>
                    <button type="button" class="bg-upload-btn" onClick={() => resumeBackgroundUpload(item.id)}>Resume</button>
                  </Show>
                  <button type="button" class="bg-upload-btn" aria-label={`Cancel upload of ${item.name}`} onClick={() => cancelBackgroundUpload(item.id)}>×</button>
                </div>
                <span class="bg-upload-bar"><i style={{ width: `${pct()}%` }} /></span>
              </div>
            );
          }}</For>
        </div>
      </Show>
      <Show when={pendingFolder()}>{request => (
        <ConfirmDialog
          title="Upload large folder?"
          description={`${request().root}/ has ${request().files.length} files (${formatFileSize(request().files.reduce((sum, file) => sum + file.size, 0))}). Upload all of them?`}
          action="Upload folder"
          destructive={false}
          onConfirm={() => { const next = request(); setPendingFolder(null); void startFolder(next); }}
          onClose={() => setPendingFolder(null)}
        />
      )}</Show>
      <Show when={folderUploads().length || fileChips().some(file => file.folder)}>
        <Suspense>
          <div class="composer-bg-uploads" aria-label="Attached folders">
            <For each={folderUploads()}>{upload => <FolderUploadChip batch={upload.batch}
              onCancel={() => { upload.cancel(); dropFolder(upload); }}
              onRetry={() => void runFolder(upload)}
              onSkipFailed={() => finishFolder(upload)} />}</For>
            <For each={fileChips().filter(file => file.folder)}>{file => <FolderUploadChip folder={file.folder} onRemove={() => removeUploadedFile(file)} />}</For>
          </div>
        </Suspense>
      </Show>
      <StatusToast
        tone="warning"
        message={staleFiles().length ? `File no longer available — re-attach: ${staleFiles().join(", ")}` : null}
        detail="Removed from the message; your text is kept."
        onDismiss={() => setStaleFiles([])}
        action={!p.textOnly && !p.imagesOnly ? { label: "Re-attach", primary: true, run: () => { setStaleFiles([]); void chooseFiles(); } } : undefined}
      />
      <ErrorToast error={uploadError()} title="Couldn’t upload the file" onDismiss={() => setUploadError(null)} />
      <Show when={mode()}>{m => <ModeChip mode={m()} onClear={clearMode} />}</Show>
      <Show when={selectedSkills().length}><div class="skill-chips" aria-label="Selected skills"><For each={selectedSkills()}>{name => <span class="mode-chip skill-chip" role="status"><Ic.SkillsIcon size={12}/><span class="mode-chip-label">/{name}</span><button type="button" class="mode-chip-x" title={`Remove ${name}`} aria-label={`Remove skill ${name}`} onClick={e => { e.preventDefault(); e.stopPropagation(); clearSkill(name); }}><Ic.CloseIcon size={10}/></button></span>}</For></div></Show>
      <Show when={!mode() && p.editingQueued}>{editing => <span class="mode-chip edit-queued" role="status" aria-label="Editing a queued message">
        <Ic.PencilIcon size={12} /><span class="mode-chip-label">Edit Queued</span>
        <button type="button" class="mode-chip-x" tabIndex={-1} title="Stop editing" aria-label="Stop editing the queued message" onClick={e => { e.preventDefault(); e.stopPropagation(); editing().onCancel(); }}><Ic.CloseIcon size={10} /></button>
      </span>}</Show>
      <div class="composer-field">
        <Show when={images().length}><div class="composer-images"><For each={images()}>{image => {
          const src = () => imageUrl(image);
          return <div class="composer-image">
            <Show when={src()} fallback={<div class="composer-image-placeholder" aria-label={image.reference ? `Image #${image.reference}` : "Attached image"} title={image.name}><Ic.FileIcon size={20}/></div>}>
              {url => <img src={url()} alt={image.reference ? `Image #${image.reference}` : "Attached image"} title="Open preview" onClick={e => { e.stopPropagation(); setViewing(images().indexOf(image)); }} />}
            </Show>
            <Show when={image.reference}><span class="composer-image-reference">#{image.reference}</span></Show>
            <button class="icon-btn" aria-label="Remove image" title="Remove image" onClick={e => { e.stopPropagation(); setImages(current => current.filter(item => item.id !== image.id)); if (image.reference) { const value = text().replaceAll(`[Image #${image.reference}]`, ""); setText(value); ta.value = value; resize(); } }}><Ic.CloseIcon size={12}/></button>
          </div>;
        }}</For></div></Show><Show when={viewing() !== null && images().length}><Suspense><Lightbox items={draftLightbox(images(), resolvedImageUrls())} index={viewing()!} onClose={() => setViewing(null)} /></Suspense></Show>
        <Show when={p.directFileUpload && fileChips().length}><div class="attach-pills" aria-label="Attached files"><For each={fileChips()}>{file => <button type="button" class="pill on" title={`Remove ${file.source.name}`} aria-label={`Remove ${file.source.name}`} onClick={e => { e.stopPropagation(); removeUploadedFile(file); }}><Ic.FileIcon size={12}/> {file.source.name} <Ic.CloseIcon size={12}/></button>}</For></div></Show>
        <ErrorToast error={imageError()} title="Couldn’t add the image" onDismiss={() => setImageError(null)} />
        <textarea readOnly={sendingLocked()}
          ref={ta}
          class={text() ? "has-value" : undefined}
          aria-label={p.inputLabel}
          onDragStart={() => { internalTextareaDrag = true; }}
          onDragEnd={() => { internalTextareaDrag = false; composerElement?.classList.remove("drop-active"); }}
          onPaste={event => {
            const others = Array.from(event.clipboardData?.files ?? []).filter(file => !file.type.startsWith("image/"));
            if (others.length && !p.textOnly && !p.imagesOnly) { event.preventDefault(); void attachMixed(Array.from(event.clipboardData!.files).map(file => ({ name: file.name, file }))); return; }
            void pasteImages(event);
          }}
          rows={1}
          // Keep the placeholder clear of the native caret without shifting typed text.
          placeholder={"\u2009" + (mode() === "btw" ? "Ask without interrupting…" : mode() === "goal" ? "Describe the objective" : mode() === "plan" ? "Plan before making changes…" : p.placeholder)}
          onInput={(e) => {
            const next = e.currentTarget.value;
            setSlashOff(false);
            setAtOff(false);
            setCaret(e.currentTarget.selectionStart ?? next.length);
            if (!e.isComposing) {
              if (!mode() && /^\/btw(?:\s|$)/.test(next) && p.onBtw && !p.editingQueued) { enterMode('btw', next.replace(/^\/btw\s*/,'')); return; }
              if (!mode() && /^\/plan(?:\s|$)/.test(next) && modes().some(m=>m.id==='plan')) {
                enterMode('plan', next.replace(/^\/plan\s*/,'')); return;
              }
              if (!mode() || mode() === "goal") {
                const absorbed = absorbGoalPrefix(next);
                if (absorbed !== null && modes().some((it) => it.id === "goal")) {
                  enterMode("goal", absorbed);
                  return;
                }
              }
            }
            write(next);
          }}
          onClick={() => setCaret(ta.selectionStart ?? text().length)}
          onKeyUp={() => setCaret(ta.selectionStart ?? text().length)}
          onKeyDown={(e) => {
            const atItemsOpen = at()?.items;
            if (atItemsOpen && atItemsOpen.length) {
              if (e.key === "ArrowDown" || e.key === "ArrowUp") {
                e.preventDefault();
                const n = atItemsOpen.length;
                setAtHi((i) => (e.key === "ArrowDown" ? (i + 1) % n : (i - 1 + n) % n));
                return;
              }
              if ((e.key === "Enter" || e.key === "Tab") && !e.shiftKey && !e.isComposing) {
                e.preventDefault();
                pickAttach(atItemsOpen[Math.min(atHi(), atItemsOpen.length - 1)]);
                return;
              }
            }
            const menu = slash();
            const items = menu ? [...menu.items, ...menu.skills] : undefined;
            if (items?.length) {
              if (e.key === "ArrowDown" || e.key === "ArrowUp") {
                e.preventDefault();
                const n = items.length;
                setSlashHi((i) => (e.key === "ArrowDown" ? (i + 1) % n : (i - 1 + n) % n));
                return;
              }
              if (((e.key === "Enter" && !e.shiftKey) || e.key === "Tab") && !e.isComposing) {
                e.preventDefault();
                const item = items[Math.min(slashHi(), items.length - 1)];
                if ("section" in item) pickSlash(item); else pickSkill(item);
                return;
              }
            }
            if (e.key === "Backspace" && mode() && !text() && ta.selectionStart === 0 && ta.selectionEnd === 0) {
              e.preventDefault();
              clearMode();
              return;
            }
            if (e.key === "ArrowRight" && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && !e.isComposing && !text() && !images().length && !mode() && !p.editingQueued && p.onEditFirstQueued) {
              e.preventDefault();
              p.onEditFirstQueued();
              return;
            }
            if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
              e.preventDefault();
              send();
            }
          }}
          onScroll={onTextareaScroll}
        />
      </div>
      <div
        ref={trackEl}
        class="composer-scroll-track"
        aria-hidden="true"
        hidden
        onMouseDown={e => { e.preventDefault(); e.stopPropagation(); }}
        onClick={e => { e.preventDefault(); e.stopPropagation(); }}
        onPointerDown={startThumbDrag}
      >
        <span ref={thumbEl} class="composer-scroll-thumb" hidden />
      </div>
      {p.controls ?? modelBtn}
      {voice}
      {sendBtn}
    </div>
    <Show when={sendWarning()}><p class="composer-warning" role="status">{sendWarning()}</p></Show>
  </>);
}

// Keep the last message reachable while the transparent dock floats over the transcript.
export function floatingDock(el: HTMLDivElement) {
  let parent: HTMLElement | null = null;
  let isSide = false;
  let prop = "--dock-height";
  let lastHeight = -1;
  const update = () => {
    if (el.closest("[hidden]")) return;
    const height = el.getBoundingClientRect().height;
    if (height <= 0 || height === lastHeight) return;
    lastHeight = height;
    parent?.style.setProperty(prop, `${height}px`);
    const scroller = parent?.querySelector<HTMLElement>(":scope > .scroll, :scope > .btw-thread");
    scrollKeeper(scroller)?.();
    if (!isSide) {
      const bounds = el.getBoundingClientRect();
      const composer = el.querySelector<HTMLElement>(".composer");
      if (composer) el.closest<HTMLElement>(".app")?.style.setProperty(
        "--composer-bottom-space", `${bounds.bottom - composer.getBoundingClientRect().bottom}px`,
      );
    }
  };
  const onSlotShown = () => {
    lastHeight = -1;
    update();
  };
  const init = () => {
    parent = el.parentElement;
    isSide = el.classList.contains("btw-composer-dock");
    prop = isSide ? "--btw-dock-height" : "--dock-height";
    parent?.addEventListener("orb:slot-shown", onSlotShown, true);
    update();
  };
  // Both docks change their sibling’s padding and their own negative
  // margin. Writing those during resize delivery can invalidate an already
  // measured thread at fractional zoom. Measure once on the next frame.
  let frame: number | undefined;
  let disposed = false;
  const observer = typeof ResizeObserver === "undefined" ? undefined : new ResizeObserver(() => {
    if (disposed) return;
    if (frame === undefined) frame = requestAnimationFrame(() => {
      frame = undefined;
      if (!disposed) update();
    });
  });
  queueMicrotask(() => {
    if (disposed) return;
    init();
    observer?.observe(el);
  });
  onCleanup(() => {
    disposed = true;
    if (frame !== undefined) cancelAnimationFrame(frame);
    observer?.disconnect();
    parent?.removeEventListener("orb:slot-shown", onSlotShown, true);
    parent?.style.removeProperty(prop);
    if (parent && !isSide) el.closest<HTMLElement>(".app")?.style.removeProperty("--composer-bottom-space");
  });
}
