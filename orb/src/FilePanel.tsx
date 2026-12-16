import { swallow } from "./log";
import { mentionText } from "./attach";
import { hasOverlay } from "./overlayLayer";
import {
  btwShortcutLabel,
  expandShortcutLabel,
  filesShortcutLabel,
  fileTreeShortcutLabel,
  hasPrimaryModifier,
  isBtwShortcut,
  isFocusModeShortcut,
} from "./keyboardShortcuts";
import { nativeInvoke } from "./clientRuns";
import * as TreeIcon from "./sidebarIcons";
import {
  lazy,
  Suspense,
  ErrorBoundary,
  createContext,
  useContext,
  createSignal,
  createEffect,
  createMemo,
  on,
  untrack,
  onCleanup,
  onMount,
  Show,
  For,
  type Component,
  type JSX,
} from "solid-js";
import { usageTelemetry } from "./usageTelemetry";
import {
  createFileClient,
  downloadFileBlob,
  downloadFileChunks,
  fileScopeKey,
  LINK_DOWNLOAD_LIMIT,
  parseFileTarget,
  relativeFilePath,
  type FileScope,
  type FileSource,
  type FileRef,
  type FileEntry,
  type FileRead,
} from "./fileResources";
import {
  FileReferenceContext,
  type ReferenceResolver,
} from "./fileReferenceContext";
import { isMarkdownFile, MdView, ReadOnlySource } from "./Markdown";
import { FileSkeleton } from "./Skeleton";
import { ErrorToast } from "./toast";
import { ApiError, connectionVersion } from "./api";
import { localBinding } from "./localAgents";
import * as Ic from "./icons";
import { saveBlob, saveFileName } from "./saveFile";

import { imageByteLimit, imageMime } from "./imageTypes";
import { scrollKeeper } from "./mission/scrollPolicy";

export function lazyRetry<P extends Record<string, unknown>>(loader: () => Promise<{ default: Component<P> }>) {
  const [Current, setCurrent] = createSignal<Component<P>>(lazy(loader));
  return {
    Component: () => Current(),
    reset() {
      setCurrent(() => lazy(loader));
    },
  };
}
let pdfRetryNonce = 0;
const pdfPreviewLazy = lazyRetry(() => {
  if (import.meta.env.DEV && pdfRetryNonce > 0) {
    const retryUrl = new URL(`./PdfPreview.tsx?retry=${pdfRetryNonce}`, import.meta.url).href;
    return import(/* @vite-ignore */ retryUrl).catch(() => import("./PdfPreview"));
  }
  return import("./PdfPreview");
});
const DiffViewer = lazy(() => import("./DiffViewer"));
const ImagePreview = lazy(() => import("./ImagePreview"));
const FileGoToPath = lazy(() => import("./FileGoToPath"));
function isStaleChunkError(err: unknown): boolean {
  const msg = err instanceof Error ? err.message : String(err ?? "");
  return /Importing a module script failed|Failed to fetch dynamically imported module|error loading dynamically imported module/i.test(msg);
}

type Tab = FileRef & { pinned: boolean; scroll?: number };
type Saved = {
  tabs: Tab[];
  active?: string;
  expanded: string[];
  open: boolean;
};
const identity = (r: FileRef) => `${r.source}:${r.path}`;
// Core permits direct report reads but never directory listings under .gemini.
const canExpand = (key: string) => !/^\.gemini(?:\/|$)/.test(key.slice(key.indexOf(":") + 1));
const isNotFound = (e: unknown) =>
  (e instanceof ApiError && e.status === 404) || /^404\b|file not found|no such file/i.test(String((e as Error)?.message ?? e));
const loadSaved = (key: string): Saved => {
  try {
    return (
      JSON.parse(sessionStorage.getItem(`orb.files:${key}`) ?? "null") ?? {
        tabs: [],
        expanded: [],
        open: false,
      }
    );
  } catch {
    return { tabs: [], expanded: [], open: false };
  }
};
type SidePanelRegistration = {
  open: () => void;
  close: () => void;
};
const SidePanelContext = createContext<{
  target: () => HTMLDivElement | undefined;
  available: () => boolean;
  visible: () => boolean;
  show: (opts?: { focus?: boolean; restore?: boolean }) => void;
  hide: (opts?: { restore?: boolean }) => void;
  register: (handle: SidePanelRegistration) => () => void;
}>();
export const useSidePanel = () => useContext(SidePanelContext);

const PanelContext = createContext<{
  toggle: () => void;
  open: () => boolean;
  available: () => boolean;
}>();
export function FilePanelButton() {
  const ctx = useContext(PanelContext);
  const side = useSidePanel();
  return (
    <><Show when={ctx?.available()}>
      <button
        class="files-toggle"
        title={`Toggle files (${filesShortcutLabel()})`}
        aria-keyshortcuts="Meta+J"
        aria-label="Files"
        aria-expanded={ctx?.open()}
        onClick={() => ctx?.toggle()}
      >
        <Ic.FileIcon size={16} />
      </button>
    </Show><Show when={side?.available()}><button class="files-toggle" title={`Toggle side question (${btwShortcutLabel()})`} aria-keyshortcuts="Meta+K Meta+Shift+J" aria-label="Side question" aria-expanded={side?.visible()} onClick={() => side?.visible() ? side.hide() : side?.show({ focus: true })}><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M20 11a8 8 0 0 1-8 8H5l-3 3V11a9 9 0 0 1 18 0Z"/><path d="M7 9h8M7 13h5"/></svg></button></Show></>
  );
}
export function FilePanelProvider(p: {
  scope: FileScope;
  /** Open mission id, if the main view is a conversation. */
  missionOpen?: string | null;
  sidebar?: () => boolean;
  onSetSidebar?: (next: boolean) => void;
  children: JSX.Element;
}) {
  const scopeKey = createMemo(() => {
    connectionVersion();
    return fileScopeKey(p.scope);
  });
  const available = () => !!(p.scope.mission?.id || p.scope.project);
  let client = createFileClient(p.scope),
    generation = 0;
  const [sideVisible, setSideVisible] = createSignal(false);
  const [sideTarget, setSideTarget] = createSignal<HTMLDivElement>();
  const [openSide, setOpenSide] = createSignal<SidePanelRegistration>();
  const [opened, setFilesOpened] = createSignal(false),
    [sources, setSources] = createSignal<FileSource[]>([]),
    [tabs, setTabs] = createSignal<Tab[]>([]),
    [active, setActive] = createSignal<string>(),
    [expanded, setExpanded] = createSignal<string[]>([]);
  // All file entry points (including links and Cmd+P) select the Files pane.
  createEffect(on(opened, isOpen => {
    if (!isOpen) return;
    usageTelemetry.action("file_viewer_open", "files");
    onCleanup(usageTelemetry.page("files", "pane"));
  }));
  const closeSidePanel = () => {
    setSideVisible(false);
    rightPaneFocused = false;
    openSide()?.close();
  };
  const setOpened = (value: boolean | ((previous: boolean) => boolean)) => {
    const next = typeof value === "function" ? value(untrack(opened)) : value;
    if (next) {
      if (untrack(sideVisible)) closeSidePanel();
    } else setSideVisible(false);
    return setFilesOpened(next);
  };
  const [directories, setDirectories] = createSignal<
      Record<string, FileEntry[]>
    >({}),
    [content, setContent] = createSignal<FileRead>(),
    [error, setError] = createSignal<string>(),
    [loading, setLoading] = createSignal(false),
    [placeholder, setPlaceholder] = createSignal(false),
    // A remembered file that is gone from this session's workspace.
    [missing, setMissing] = createSignal<string>();
  const [tree, setTree] = createSignal(true),
    [sourceMode, setSourceMode] = createSignal(false),
    [maximized, setMaximized] = createSignal(false),
    // Split: the panel takes the window's right half at full height, the sidebar steps aside.
    [split, setSplit] = createSignal(false),
    [search, setSearch] = createSignal<string | null>(null),
    [goOpen, setGoOpen] = createSignal(false),
    [results, setResults] = createSignal<FileRef[]>([]),
    [choices, setChoices] = createSignal<FileRef[]>([]),
    [notice, setNotice] = createSignal("");
  const [history, setHistory] = createSignal<FileRef[]>([]),
    [historyIndex, setHistoryIndex] = createSignal(-1);
  let panel: HTMLElement | undefined,
    sideAside: HTMLElement | undefined,
    viewer: HTMLDivElement | undefined,
    searchInput: HTMLInputElement | undefined;
  let zenRestore: { sidebar: boolean; panel: "files" | "side" | "none" } | null = null;
  const focusSideComposer = () => {
    requestAnimationFrame(() => {
      sideTarget()?.querySelector<HTMLTextAreaElement>("textarea")?.focus({ preventScroll: true });
    });
  };
  let cache = new Map<string, Promise<FileRef[]>>(),
    queue = new Map<string, ((r: FileRef[] | Error) => void)[]>(),
    batchTimer: ReturnType<typeof setTimeout> | undefined,
    rootPromise: Promise<FileSource[]> | undefined,
    readGeneration = 0;
  let layoutMarker: HTMLSpanElement | undefined;
  const [layout, setLayout] = createSignal<HTMLElement>();
  const [panelTab, setPanelTab] = createSignal<"files" | "changes">("files");
  onMount(() => {
    const app=layoutMarker?.closest<HTMLElement>(".app");
    setLayout(app ?? undefined);
    const width=Number(localStorage.getItem("orb.files.width"));
    if(app&&width>0)app.style.setProperty("--file-panel-width",`${width}px`);
    const onOpenChanges = () => {
      if (p.scope.mission?.id) {
        setOpened(true);
        setPanelTab("changes");
      }
    };
    window.addEventListener("orb:open-changes", onOpenChanges);
    onCleanup(() => window.removeEventListener("orb:open-changes", onOpenChanges));
  });
  // The side-question column is only for an open mission. Leaving that view
  // (Resources, Inbox, …) must drop it even if the panel unmounted without
  // clearing sideVisible, otherwise the grid keeps the empty right half.
  // When `missionOpen` is omitted (standalone fixtures), fall back to whether
  // a `SideQuestions` instance is currently registered via `openSide()`.
  const onMission = () => p.missionOpen === undefined ? !!openSide() : !!p.missionOpen;
  const sideOpen = () => sideVisible() && !!openSide() && onMission();
  createEffect(() => {
    if (!onMission()) {
      if (sideVisible()) setSideVisible(false);
    }
  });
  createEffect(() => {
    const app = layout();
    const side = sideOpen();
    // A mission-scoped file pane must not keep the right column after the
    // conversation is gone (Resources, Inbox, and the other top-level pages).
    const files = opened() && (p.missionOpen !== undefined && onMission() ? !!p.scope.mission : !!(p.scope.mission || p.scope.project));
    if (app) { app.dataset.filesOpen = String(files || side); app.dataset.editorExpanded=String((files || side)&&maximized()); app.dataset.filesSplit=String((files || side)&&split()); }
  });
  onCleanup(() => {
    const app = layout();
    if (app) { delete app.dataset.filesOpen; delete app.dataset.editorExpanded; delete app.dataset.filesSplit; }
  });
  const selected = createMemo(() =>
    tabs().find((t) => identity(t) === active()),
  );
  // The session (mission or project) that tabs/active/expanded/opened belong
  // to. These signals are that session's state, so they are only ever saved
  // under its key: when the scope changes, effects may run before the scope
  // effect below loads the new session, and they must not write the previous
  // session's file under the new session's key.
  const [stateKey, setStateKey] = createSignal<string>();
  let persistable = false;
  function persist() {
    const key = stateKey();
    if (!key || !persistable) return;
    try {
      sessionStorage.setItem(
        `orb.files:${key}`,
        JSON.stringify({
          tabs: tabs(),
          active: active(),
          expanded: expanded(),
          open: opened(),
        }),
      );
    } catch {}
  }
  async function ensureRoots() {
    if (!rootPromise) {
      const g = generation;
      rootPromise = client
        .roots()
        .then((r) => {
          if (g === generation) {
            setSources(r);
            if (!expanded().length)
              setExpanded(r.filter((s) => s.available).map((s) => s.id + ":"));
          }
          return r;
        })
        .catch((e) => {
          if (g === generation) {
            rootPromise = undefined;
            setError(String(e.message ?? e));
          }
          throw e;
        });
    }
    return rootPromise;
  }
  // What the side pane belongs to: the mission (or project), not
  // its machine or connection details. Refreshing the same mission must not
  // close an open side question.
  let shownFor: string | undefined;
  createEffect(
    on([scopeKey, connectionVersion], ([key]) => {
      generation++;
      readGeneration++;
      client = createFileClient(untrack(() => p.scope));
      rootPromise = undefined;
      cache = new Map();
      if (batchTimer) clearTimeout(batchTimer);
      batchTimer = undefined;
      for (const callbacks of queue.values()) callbacks.forEach((cb) => cb([]));
      queue = new Map();
      const saved = loadSaved(key);
      persistable = untrack(available);
      setMissing(undefined);
      setTabs(saved.tabs);
      setActive(saved.active);
      setExpanded(saved.expanded.filter(canExpand));
      const owner = untrack(() => p.missionOpen ?? p.scope.mission?.id ?? `project:${p.scope.project ?? ""}`);
      setFilesOpened(saved.open);
      if (owner !== shownFor) {
        setPanelTab("files");
        zenRestore = null;
        if (saved.open) setSideVisible(false);
      }
      shownFor = owner;
      setDirectories({});
      setSources([]);
      setContent(undefined);
      setError(undefined);
      setResults([]);
      setChoices([]);
      setSearch(null);
      setGoOpen(false);
      setHistory([]);
      setHistoryIndex(-1);
      setStateKey(key);
    }),
  );
  createEffect(() => {
    opened();
    tabs();
    active();
    expanded();
    persist();
  });
  function rememberScroll() {
    if (viewer && active())
      setTabs((ts) =>
        ts.map((t) =>
          identity(t) === active() ? { ...t, scroll: viewer!.scrollTop } : t,
        ),
      );
  }
  function openFile(ref: FileRef, pinned = false, record = true) {
    rememberScroll();
    const key = identity(ref);
    setMissing(undefined);
    setPanelTab("files");
    setOpened(true);
    rightPaneFocused = true;
    setSearch(null);
    setGoOpen(false);
    setChoices([]);
    setTabs((ts) => {
      const existing = ts.find((t) => identity(t) === key);
      return existing
        ? ts.map((t) =>
            identity(t) === key
              ? { ...t, ...ref, pinned: t.pinned || pinned }
              : t,
          )
        : [...ts.filter((t) => t.pinned), { ...ref, pinned }];
    });
    setActive(key);
    setExpanded((xs) => {
      if (!canExpand(key)) return xs;
      const path = ref.path.split("/");
      const next = new Set(xs);
      next.add(ref.source + ":");
      for (let i = 1; i < path.length; i++)
        next.add(`${ref.source}:${path.slice(0, i).join("/")}`);
      return [...next];
    });
    if (record) {
      const next = [...history().slice(0, historyIndex() + 1), ref];
      setHistory(next);
      setHistoryIndex(next.length - 1);
    }
  }
  function openFolder(source: string, path: string) {
    setPanelTab("files");
    setOpened(true);
    setTree(true);
    rightPaneFocused = true;
    setSearch(null);
    setGoOpen(false);
    setChoices([]);
    setExpanded((xs) => {
      const next = new Set(xs);
      next.add(source + ":");
      const parts = path.split("/").filter(Boolean);
      for (let i = 1; i <= parts.length; i++)
        next.add(`${source}:${parts.slice(0, i).join("/")}`);
      return [...next];
    });
    void list(source, path);
  }
  async function list(source: string, path: string) {
    const g = generation,
      key = `${source}:${path}`;
    if (directories()[key]) return;
    try {
      await ensureRoots();
      // The scope changed while the roots loaded: this path belongs to the
      // previous session's workspace.
      if (g !== generation) return;
      const r = await client.call(source, { action: "list", path });
      if (g === generation) {
        setDirectories((d) => ({ ...d, [key]: r.entries ?? [] }));
        if (r.truncated)
          setNotice("Some entries are omitted; narrow the search.");
      }
    } catch (e) {
      if (g === generation) setError((e as Error).message);
    }
  }
  createEffect(() => {
    if (opened())
      void ensureRoots()
        .then((roots) => {
          for (const root of roots) if (root.available) void list(root.id, "");
        })
        .catch(swallow("filePanel.ensureRoots"));
  });
  createEffect(() => {
    for (const key of expanded()) {
      const split = key.indexOf(":");
      if (opened()) void list(key.slice(0, split), key.slice(split + 1));
    }
  });
  const [refreshingFiles,setRefreshingFiles]=createSignal(false);
  async function refreshFiles(){
    if(refreshingFiles())return;
    setRefreshingFiles(true);
    rememberScroll();
    try {
      cache.clear();rootPromise=undefined;setDirectories({});
      const roots=await ensureRoots();
      await Promise.all(roots.filter(root=>root.available).map(root=>list(root.id,"")));
      await Promise.all(expanded().map(key=>{const split=key.indexOf(":");return list(key.slice(0,split),key.slice(split+1));}));
      await readSelected();
    } catch(error){setError(String(error));}
    finally{setRefreshingFiles(false);}
  }
  async function readSelected() {
    const ref = selected();
    if (!ref) return;
    const g = ++readGeneration, scope = generation;
    setLoading(true);
    setPlaceholder(false);
    setError(undefined);
    setContent(undefined);
    const timer = setTimeout(() => {
      if (g === readGeneration) setPlaceholder(true);
    }, 300);
    try {
      await ensureRoots();
      // Never ask another session's workspace for this session's file.
      if (g !== readGeneration || scope !== generation) return;
      const r = await client.call(ref.source, {
        action: "read",
        path: ref.path,
      });
      if (g !== readGeneration) return;
      if (client.currentSources().length !== sources().length)
        setSources(client.currentSources());
      setContent(r as FileRead);
      requestAnimationFrame(() => {
        if (g !== readGeneration || !viewer) return;
        if (ref.line) {
          setSourceMode(true);
          requestAnimationFrame(() =>
            viewer
              ?.querySelector(`[data-line="${ref.line}"]`)
              ?.scrollIntoView({ block: "center" }),
          );
        } else viewer.scrollTop = ref.scroll ?? 0;
      });
    } catch (e) {
      if (g !== readGeneration) return;
      if (isNotFound(e)) {
        // The remembered file was deleted: drop its tab and show the
        // empty panel with a quiet note instead of the raw server error.
        const gone = identity(ref);
        setTabs((ts) => ts.filter((t) => identity(t) !== gone));
        setActive(undefined);
        setMissing(ref.path);
      } else setError((e as Error).message);
    } finally {
      clearTimeout(timer);
      if (g === readGeneration) {
        setLoading(false);
        setPlaceholder(false);
      }
    }
  }
  createEffect(() => {
    active();
    // Read only once this scope's own state is loaded.
    if (opened() && stateKey() === scopeKey()) void readSelected();
  });
  async function flushReferences() {
    batchTimer = undefined;
    const pending = queue;
    queue = new Map();
    const g = generation;
    let result: (path: string) => FileRef[] | Error = () => [];
    try {
      const { resolveBatch } = await import("./fileReferenceBatch");
      if (g !== generation) return;
      result = await resolveBatch(client, ensureRoots, !!p.scope.mission, [...pending.keys()]);
      if (g === generation) {
        const latest = client.currentSources();
        if (latest.length !== sources().length) setSources(latest);
      }
    } catch {
      result = () => new Error("Could not load file links. Retry or reopen Orb.");
    } finally {
      for (const [path, callbacks] of pending)
        callbacks.forEach(cb => cb(g === generation ? result(path) : []));
    }
  }
  // Resolve links and images against the same document, even across async panel switches.
  function documentTarget(raw: string) {
    const target = parseFileTarget(raw), ref = selected();
    if (!target || !ref?.source) return;
    const path = relativeFilePath(ref.path, target.path);
    if (path === null) return;
    const c = client, g = generation;
    return {
      path, source: ref.source,
      async resolve(): Promise<FileRef[]> {
        const r = await c.call(ref.source, { action: "resolve", paths: [path] });
        if (g !== generation) return [];
        const latest = c.currentSources();
        setSources(previous => previous.length === latest.length && previous.every((s, i) => s === latest[i]) ? previous : latest);
        return (r.results?.[0]?.matches ?? []).map(m => ({
          ...m, source: m.source ?? ref.source, line: target.line,
        }));
      },
    };
  }
  const resolver: ReferenceResolver = {
    async loadImage(path) {
      scopeKey();
      const g = generation, c = client;
      const result = await c.loadImage(path, async () => {
        cache.delete(path);
        // An uploaded image can still be available when workspace lookup fails.
        const refs = await resolver.resolve(path).catch(() => []);
        if (!refs.length) rootPromise = undefined;
        return refs;
      });
      return g === generation ? result : null;
    },
    resolve(raw, fresh) {
      const parsed = parseFileTarget(raw);
      if (!parsed) return Promise.resolve([]);
      const path = parsed.path;
      if (fresh) {
        cache.delete(path);
        // A retry also re-asks for the roots: the node may have come back.
        if (!sources().length || sources().some(s => !s.available) ||
            (p.scope.mission && !sources().some(s => s.id === "workspace" || s.id === "local")))
          rootPromise = undefined;
      }
      let lookup = cache.get(path);
      if (!lookup) {
        lookup = new Promise<FileRef[]>((resolve, reject) => {
          queue.set(path, [...(queue.get(path) ?? []),
            result => result instanceof Error ? reject(result) : resolve(result)]);
          batchTimer ??= setTimeout(() => void flushReferences(), 80);
        });
        cache.set(path, lookup);
        lookup.catch(() => {
          if (cache.get(path) === lookup) cache.delete(path);
        });
      }
      return lookup.then(refs => refs.map(r => ({ ...r, line: parsed.line })));
    },
    open(refs) {
      // A link asks for one file, not for the browser: a panel it opens starts without the
      // file tree (Cmd/Ctrl+Shift+B shows it). A panel that is already open keeps its layout.
      if (refs.length === 1) { if (!opened()) setTree(false); openFile(refs[0]); }
      else {
        setOpened(true);
        setChoices(refs);
      }
    },
    search(query) {
      setOpened(true);
      setSearch(query);
    },
    async download(ref) {
      const g = generation, c = client;
      const blob = await downloadFileBlob((source, op) => c.call(source, op), ref, { limit: LINK_DOWNLOAD_LIMIT });
      if (g === generation) await saveBlob(blob, saveFileName(ref.name || ref.path));
    },
  };
  createEffect(() => {
    const query = search();
    if (query === null) return;
    const g = generation;
    let cancelled = false;
    const c = client;
    const timer = setTimeout(async () => {
      try {
        const roots = await ensureRoots();
        const found = await Promise.all(
          roots
            .filter((s) => s.available)
            .map(async (r) => {
              const result = await c.call(r.id, { action: "search", query });
              return (result.entries ?? []).map((e) => ({
                ...e,
                source: r.id,
              }));
            }),
        );
        if (!cancelled && g === generation) setResults(found.flat());
      } catch (e) {
        if (!cancelled && g === generation) setError((e as Error).message);
      }
    }, 200);
    onCleanup(() => {
      cancelled = true;
      clearTimeout(timer);
    });
  });
  // Remember the most recently interacted pane, including clicks on read-only
  // source text and toolbar buttons that Safari does not focus on click.
  let rightPaneFocused = false;
  const trackPane = (event: Event) => {
    const target = event.target as Node | null;
    rightPaneFocused = !!(target && (panel?.contains(target) || sideAside?.contains(target)));
  };
  onMount(()=>{window.addEventListener("pointerdown",trackPane,true);window.addEventListener("focusin",trackPane,true);});
  onCleanup(()=>{window.removeEventListener("pointerdown",trackPane,true);window.removeEventListener("focusin",trackPane,true);});
  function keys(e: KeyboardEvent) {
    if (e.defaultPrevented || e.isComposing || hasOverlay()) return;
    if (isFocusModeShortcut(e)) {
      const active = document.activeElement;
      const inRightPane =
        (opened() && !!(panel?.contains(active) || rightPaneFocused)) ||
        (sideVisible() && !!(sideAside?.contains(active) || rightPaneFocused));
      if (inRightPane && available()) {
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!e.repeat) {
          setSplit(false);
          setMaximized(v => !v);
        }
        return;
      }
      if (p.onSetSidebar) {
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!e.repeat) {
          if (maximized()) {
            setMaximized(false);
            return;
          }
          const sbOpen = p.sidebar?.() ?? false;
          const filesOpen = opened() && available();
          const sideOpen = sideVisible() && available();
          if (sbOpen || filesOpen || sideOpen) {
            zenRestore = {
              sidebar: sbOpen,
              panel: filesOpen ? "files" : sideOpen ? "side" : "none",
            };
            p.onSetSidebar(false);
            setFilesOpened(false);
            setSideVisible(false);
            setSplit(false);
          } else if (zenRestore) {
            const restore = zenRestore;
            zenRestore = null;
            p.onSetSidebar(restore.sidebar);
            if (restore.panel === "files" && available()) setOpened(true);
            else if (restore.panel === "side" && openSide()) {
              setFilesOpened(false);
              setSideVisible(true);
              openSide()?.open();
            }
          } else {
            p.onSetSidebar(true);
          }
        }
        return;
      }
      if ((opened() || sideVisible()) && available()) {
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!e.repeat) {
          setSplit(false);
          setMaximized(v => !v);
        }
        return;
      }
    }
    if (openSide() && onMission() && isBtwShortcut(e)) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!e.repeat) {
        zenRestore = null;
        if (sideVisible()) {
          const sideComposer = sideTarget()?.querySelector<HTMLTextAreaElement>("textarea");
          if (e.shiftKey || (sideComposer && document.activeElement === sideComposer)) {
            closeSidePanel();
          } else {
            focusSideComposer();
          }
        } else {
          setFilesOpened(false);
          setSideVisible(true);
          openSide()?.open();
          rightPaneFocused = true;
          focusSideComposer();
        }
      }
      return;
    }
    if (!available()) return;
    if (opened() && hasPrimaryModifier(e) && !e.altKey && e.shiftKey && (e.code === "KeyB" || e.key.toLowerCase() === "b")) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!e.repeat) setTree(v => !v);
      return;
    }
    if ((opened() || sideVisible()) && hasPrimaryModifier(e) && !e.altKey && e.shiftKey && (e.code === "KeyE" || e.key.toLowerCase() === "e")) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!e.repeat) { setMaximized(false); setSplit(v => !v); }
      return;
    }
    if (hasPrimaryModifier(e) && !e.altKey && !e.shiftKey && (e.code === "KeyJ" || e.key.toLowerCase() === "j")) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!e.repeat) {
        zenRestore = null;
        setOpened(v => {
          const next = !v;
          rightPaneFocused = next;
          return next;
        });
      }
      return;
    }
    if (hasPrimaryModifier(e) && !e.altKey && !e.shiftKey && (e.code === "KeyP" || e.key.toLowerCase() === "p")) {
      e.preventDefault();
      e.stopImmediatePropagation();
      zenRestore = null;
      setOpened(true);
      rightPaneFocused = true;
      setGoOpen(false);
      setSearch("");
      requestAnimationFrame(() => searchInput?.focus());
      return;
    }
    if (opened() && hasPrimaryModifier(e) && !e.altKey && !e.shiftKey && (e.code === "KeyG" || e.key.toLowerCase() === "g")) {
      e.preventDefault();
      e.stopImmediatePropagation();
      setPanelTab("files");
      setSearch(null);
      setChoices([]);
      setGoOpen(true);
      return;
    }
    if (
      opened() &&
      hasPrimaryModifier(e) &&
      !e.altKey &&
      !e.shiftKey &&
      e.key === "/" &&
      (panel?.contains(document.activeElement) || rightPaneFocused)
    ) {
      e.preventDefault();
      e.stopImmediatePropagation();
      setSourceMode((v) => !v);
      return;
    }
    if (e.key === "Escape" && document.querySelector(".find-bar")) return;
    if (e.key === "Escape" && opened() && (maximized() || split() || panel?.contains(document.activeElement))) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (goOpen()) setGoOpen(false);
      else if (search() !== null) setSearch(null);
      else if (maximized()) setMaximized(false);
      else if (split()) setSplit(false);
      else { setOpened(false); rightPaneFocused = false; }
    }
  }
  const closeSideOnEscape = (event: KeyboardEvent) => {
    if (event.key === "Escape" && !event.defaultPrevented && !event.isComposing && !hasOverlay() && !document.querySelector(".find-bar") && sideVisible()) {
      event.preventDefault();
      if (maximized()) setMaximized(false);
      else if (split()) setSplit(false);
      else closeSidePanel();
    }
  };
  onMount(() => window.addEventListener("keydown", closeSideOnEscape));
  onCleanup(() => window.removeEventListener("keydown", closeSideOnEscape));
  onMount(() => window.addEventListener("keydown", keys, true));
  onCleanup(() => {
    window.removeEventListener("keydown", keys, true);
    if (batchTimer) clearTimeout(batchTimer);
  });
  function resize(e: PointerEvent, inside = false) {
    e.preventDefault();
    const target = e.currentTarget as HTMLElement;
    target.setPointerCapture(e.pointerId);
    const start = e.clientX;
    const activePanel = target.closest<HTMLElement>(".file-panel") ?? panel;
    const initial = inside
      ? (activePanel?.querySelector(".file-tree")?.getBoundingClientRect().width ??
        220)
      : (activePanel?.getBoundingClientRect().width ?? 480);
    const app = activePanel?.closest<HTMLElement>(".app");
    const conversation = !inside
      ? [...(app?.querySelectorAll<HTMLElement>(".scroll") ?? [])].find(el => !el.closest("[hidden]"))
      : undefined;
    const sideThread = !inside ? activePanel?.querySelector<HTMLElement>(".btw-thread") : undefined;
    const viewportTop = conversation?.getBoundingClientRect().top ?? 0;
    const anchor = conversation && !scrollKeeper(conversation)
      ? Array.from(conversation.querySelectorAll<HTMLElement>(".user, .agent-turn p, .agent-turn li, .agent-turn pre, .md-view p, .md-view pre"))
          .find(el => el.getBoundingClientRect().bottom > viewportTop + 1)
      : undefined;
    const anchorTop = anchor?.getBoundingClientRect().top;
    const initialScroll = conversation?.scrollTop ?? 0;
    const restoreAnchor = () => {
      scrollKeeper(sideThread)?.();
      if (!conversation) return;
      // The conversation's own keeper follows the bottom or keeps its anchor.
      const keeper = scrollKeeper(conversation);
      if (keeper) return keeper();
      if (anchor?.isConnected && anchorTop !== undefined) conversation.scrollTop += anchor.getBoundingClientRect().top - anchorTop;
      else conversation.scrollTop = initialScroll;
    };
    const sidebarWidth = app ? parseFloat(getComputedStyle(app).gridTemplateColumns) || 0 : 0;
    const maximum = Math.max(480, (app?.clientWidth ?? window.innerWidth) - sidebarWidth - 420);
    const move = (event: PointerEvent) => {
      const value = inside
        ? Math.max(150, Math.min(400, initial + event.clientX - start))
        : Math.max(
            480,
            Math.min(maximum, initial + start - event.clientX),
          );
      (inside ? activePanel : app)?.style.setProperty(
        inside ? "--file-tree-width" : "--file-panel-width",
        `${value}px`,
      );
      restoreAnchor();
      try {
        localStorage.setItem(
          inside ? "orb.files.treeWidth" : "orb.files.width",
          String(value),
        );
      } catch {}
    };
    const end = () => {
      requestAnimationFrame(() => requestAnimationFrame(restoreAnchor));
      target.removeEventListener("lostpointercapture", end);
      target.removeEventListener("pointermove", move);
      target.removeEventListener("pointerup", end);
      target.removeEventListener("pointercancel", end);
    };
    target.addEventListener("pointermove", move);
    target.addEventListener("pointerup", end);
    target.addEventListener("pointercancel", end);
    target.addEventListener("lostpointercapture", end);
  }
  function Rows(q: { source: string; path: string; depth: number }) {
    const key = () => `${q.source}:${q.path}`;
    return (
      <For each={directories()[key()] ?? []}>
        {(entry) => {
          const ref = { ...entry, source: q.source };
          const dir = entry.kind === "dir",
            expandedKey = identity(ref);
          return (
            <div class="file-tree-node">
              <button
                role="treeitem"
                aria-level={q.depth + 1}
                aria-expanded={
                  dir ? expanded().includes(expandedKey) : undefined
                }
                aria-selected={active() === identity(ref)}
                class={`file-tree-row ${active() === identity(ref) ? "selected" : ""}`}
                draggable={true}
                onDragStart={(e) => {
                  const token = mentionText({ kind: dir ? "folder" : "file", path: entry.path });
                  e.dataTransfer?.setData("application/x-orb-mention", token);
                  e.dataTransfer?.setData("text/plain", token);
                  if (e.dataTransfer) e.dataTransfer.effectAllowed = "copy";
                }}

                onClick={() =>
                  dir
                    ? setExpanded((xs) =>
                        xs.includes(expandedKey)
                          ? xs.filter((x) => x !== expandedKey)
                          : [...xs, expandedKey],
                      )
                    : openFile(ref)
                }
                onDblClick={() => !dir && openFile(ref, true)}
              >
                <span>
                  {dir ? (
                    expanded().includes(expandedKey) ? (
                      <Ic.ChevronDown size={12} />
                    ) : (
                      <Ic.ChevronRight size={12} />
                    )
                  ) : (
                    <Ic.FileIcon size={14} />
                  )}
                </span>
                <Show when={dir}><span class="file-folder-icon">{expanded().includes(expandedKey)?<TreeIcon.FolderOpen size={14}/>:<TreeIcon.Folder size={14}/>}</span></Show>
                <span class="file-entry-name">{entry.name}</span>
              </button>
              <Show when={dir && expanded().includes(expandedKey)}>
                <div class="file-tree-children" role="group"><Rows source={q.source} path={entry.path} depth={q.depth + 1} /></div>
              </Show>
            </div>
          );
        }}
      </For>
    );
  }
  const [showImage, setShowImage] = createSignal(true);
  createEffect(on(() => [active(), scopeKey(), content()], () => setShowImage(true)));
  const [showPdf, setShowPdf] = createSignal(false);
  createEffect(on(() => [active(), scopeKey(), content()], () => setShowPdf(false)));
  const isLocalFile = () => sources().some(s => s.id === selected()?.source && s.local);
  async function loadPreviewBytes(signal: AbortSignal): Promise<Uint8Array> {
    const ref = selected();
    if (!ref) throw new Error("No file selected");
    const c = client;
    const chunks = await downloadFileChunks((source, op) => c.call(source, op), ref, {
      signal,
      limit: 50 * 1024 * 1024,
      tooBig: "File preview is limited to 50 MB. Open the full file externally.",
    });
    const bytes = new Uint8Array(chunks.reduce((n, chunk) => n + chunk.length, 0));
    let position = 0;
    for (const chunk of chunks) { bytes.set(chunk, position); position += chunk.length; }
    return bytes;
  }
  async function revealFile() {
    const ref = selected();
    if (!ref) return;
    setError(undefined);
    try {
      await client.call(ref.source, { action: "reveal", path: ref.path });
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }
  const [downloads, setDownloads] = createSignal<
    Record<string, { received: number; total: number; abort: AbortController }>
  >({});
  // Files saved this session, keyed by identity + size + mtime so a changed
  // file can be downloaded again. A second click reveals the saved copy.
  const [downloaded, setDownloaded] = createSignal<Record<string, true>>({});
  const downloadKey = (ref: NonNullable<ReturnType<typeof selected>>) => `${identity(ref)}:${content()?.size ?? ""}:${content()?.modified ?? ""}`;
  onCleanup(() => {
    for (const item of Object.values(downloads())) item.abort.abort();
  });
  const formatBytesShort = (bytes: number) =>
    bytes < 1024
      ? `${bytes} B`
      : bytes < 1048576
        ? `${Math.round(bytes / 1024)} KB`
        : `${(bytes / 1048576).toFixed(1)} MB`;
  const activeDownload = createMemo(() => {
    const ref = selected();
    return ref ? downloads()[identity(ref)] : undefined;
  });
  const isDownloaded = createMemo(() => {
    const ref = selected();
    return !!ref && !!downloaded()[downloadKey(ref)];
  });
  async function download() {
    const ref = selected();
    if (!ref) return;
    const invoke = nativeInvoke();
    if (isDownloaded() && invoke) {
      try { await invoke("reveal_download", { name: ref.name }); }
      catch (e) { setError(e instanceof Error ? e.message : String(e)); }
      return;
    }
    const key = identity(ref);
    const existing = downloads()[key];
    if (existing) {
      existing.abort.abort();
      setDownloads((prev) => {
        const next = { ...prev };
        delete next[key];
        return next;
      });
      return;
    }
    setError(undefined);
    const abort = new AbortController();
    const initialTotal = content()?.size ?? 0;
    setDownloads((prev) => ({
      ...prev,
      [key]: { received: 0, total: initialTotal, abort },
    }));
    try {
      const c = client;
      const blob = await downloadFileBlob((source, op) => c.call(source, op), ref, {
        signal: abort.signal,
        onProgress: (received, total) =>
          setDownloads((prev) =>
            prev[key]
              ? { ...prev, [key]: { ...prev[key], received, total } }
              : prev,
          ),
      });
      abort.signal.throwIfAborted();
      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = ref.name;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      setDownloaded((prev) => ({ ...prev, [downloadKey(ref)]: true }));
    } catch (e) {
      if (!abort.signal.aborted) {
        setError((e as Error).message);
      }
    } finally {
      setDownloads((prev) => {
        if (prev[key]?.abort !== abort) return prev;
        const next = { ...prev };
        delete next[key];
        return next;
      });
    }
  }
  const closeTab = (key: string) => {
    rememberScroll();
    setTabs((ts) => ts.filter((t) => identity(t) !== key));
    if (active() === key)
      setActive(tabs().at(-1) ? identity(tabs().at(-1)!) : undefined);
  };
  return (
    <SidePanelContext.Provider value={{
      target: sideTarget,
      available: () => !!openSide(),
      visible: sideVisible,
      show: (opts?: { focus?: boolean; restore?: boolean }) => {
        if (!openSide()) return;
        if (opts?.restore) {
          if (untrack(opened)) return;
          setSideVisible(true);
          return;
        }
        zenRestore = null;
        setFilesOpened(false);
        setSideVisible(true);
        openSide()?.open();
        if (opts?.focus) {
          rightPaneFocused = true;
          focusSideComposer();
        }
      },
      hide: (opts?: { restore?: boolean }) => {
        if (opts?.restore) {
          setSideVisible(false);
          rightPaneFocused = false;
          return;
        }
        closeSidePanel();
      },
      register: handle => {
        setOpenSide(() => handle);
        // A side question that unmounts and immediately mounts again (a
        // re-render of the mission view) keeps the pane open; only a real
        // removal hides it. Hide in an effect too, so a missed microtask
        // cannot leave the empty column reserved.
        return () => {
          setOpenSide(prev => (prev === handle ? undefined : prev));
          queueMicrotask(() => { if (!openSide()) setSideVisible(false); });
        };
      },
    }}>
    <PanelContext.Provider
      value={{
        toggle: () => {
          zenRestore = null;
          setOpened(v => {
            const next = !v;
            rightPaneFocused = next;
            return next;
          });
        },
        open: opened,
        available,
      }}
    >
      <FileReferenceContext.Provider value={resolver}>
        <span ref={layoutMarker} hidden />
        {p.children}
        <aside ref={el => { sideAside = el; }} class="btw-sidebar" classList={{ "file-panel": sideOpen(), maximized: sideOpen() && maximized() }} style={{ display: sideOpen() ? undefined : "none" }} aria-label="Side question panel"><div class="file-panel-resize" role="separator" aria-label="Resize side question panel" aria-orientation="vertical" onPointerDown={e=>resize(e)} /><div class="btw-drag-strip" data-orb-drag-region /><div ref={setSideTarget} class="btw-sidebar-content" /></aside>
        <Show when={opened() && (p.missionOpen !== undefined && onMission() ? !!p.scope.mission : !!(p.scope.mission || p.scope.project))}>
          <aside
            ref={(el) => {
              panel = el;
              el.style.setProperty(
                "--file-tree-width",
                `${Number(localStorage.getItem("orb.files.treeWidth")) || 220}px`,
              );
              requestAnimationFrame(() =>
                el
                  .closest<HTMLElement>(".app")
                  ?.style.setProperty(
                    "--file-panel-width",
                    `${Number(localStorage.getItem("orb.files.width")) || Math.round((window.innerWidth - 220) * 0.45)}px`,
                  ),
              );
            }}
            class={`file-panel ${maximized() ? "maximized" : ""}`}
            aria-label="Files"
            tabIndex={-1}
          >
            <div
              class="file-panel-resize"
              role="separator"
              aria-label="Resize file panel"
              onPointerDown={(e) => resize(e)}
            />
            <div class="file-tabs file-header" data-orb-drag-region>
              
              <button aria-label={maximized()?"Restore conversation":"Expand file editor"} title={maximized()?`Restore conversation (${expandShortcutLabel()})`:`Expand file editor (${expandShortcutLabel()})`} aria-keyshortcuts="Meta+\\" aria-pressed={maximized()} onClick={()=>{setSplit(false);setMaximized(v=>!v);}}>
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d={maximized()?"M4 9h5V4m6 0v5h5M4 15h5v5m6 0v-5h5":"M9 4H4v5m11-5h5v5M4 15v5h5m11-5v5h-5"}/></svg>
              </button>
              <button aria-label={split()?"Exit side-by-side view":"Side by side, full height"} title={split()?"Exit side-by-side view (⌘⇧E or Esc)":"Side by side, full height (⌘⇧E)"} aria-keyshortcuts="Meta+Shift+E" aria-pressed={split()} onClick={()=>{setMaximized(false);setSplit(v=>!v);}}>
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="2"/><path d="M12 4v16"/>{split()?<path d="M15 10l-2 2 2 2"/>:<path d="M16 10l2 2-2 2"/>}</svg>
              </button>
              <button
                aria-label="Toggle file explorer"
                title={`Toggle file explorer (${fileTreeShortcutLabel()})`}
                aria-keyshortcuts="Meta+Shift+B"
                aria-expanded={tree()}
                onClick={() => setTree((v) => !v)}
              >
                <Ic.SidebarIcon size={16} />
              </button>
              <button
                aria-label="Find file"
                onClick={() => {
                  setPanelTab("files");
                  setGoOpen(false);
                  setSearch("");
                  requestAnimationFrame(() => searchInput?.focus());
                }}
              >
                <Ic.SearchIcon size={16} />
              </button>
              <button
                aria-label="Go to path"
                title="Go to path (⌘G)"
                aria-keyshortcuts="Meta+G"
                onClick={() => {
                  setPanelTab("files");
                  setSearch(null);
                  setChoices([]);
                  setGoOpen(true);
                }}
              >
                <TreeIcon.FolderOpen size={16} />
              </button>
              <Show when={p.scope.mission?.id}>
                <div class="file-panel-tabs" role="tablist" aria-label="Workspace view">
                  <button
                    type="button"
                    role="tab"
                    aria-selected={panelTab() === "files"}
                    class={panelTab() === "files" ? "active" : ""}
                    onClick={() => setPanelTab("files")}
                  >
                    Files
                  </button>
                  <button
                    type="button"
                    role="tab"
                    aria-selected={panelTab() === "changes"}
                    class={panelTab() === "changes" ? "active" : ""}
                    onClick={() => setPanelTab("changes")}
                  >
                    Changes
                  </button>
                </div>
              </Show>
              <div class="file-tab-list" data-orb-drag-region>
                <Show when={!tabs().length && !p.scope.mission?.id}>
                  <span class="file-header-title" data-orb-drag-region>Files</span>
                </Show>
                <For each={tabs()}>
                  {(tab) => (
                    <div
                      class={`file-tab ${active() === identity(tab) ? "selected" : ""}`}
                    >
                      <button
                        style={{
                          "font-style": tab.pinned ? "normal" : "italic",
                        }}
                        title={tab.path}
                        onClick={() => openFile(tab, tab.pinned)}
                        onDblClick={() => openFile(tab, true)}
                      >
                        <Ic.FileIcon size={14} />
                        <span>{tab.name}</span>
                      </button>
                      <button
                        aria-label={`Close ${tab.name}`}
                        onClick={() => closeTab(identity(tab))}
                      >
                        <Ic.CloseIcon size={14} />
                      </button>
                    </div>
                  )}
                </For>
              </div>
              <Show when={isMarkdownFile(selected()?.name ?? "")}>
                <button
                  class="file-mode"
                  title="Toggle Markdown/source (⌘/)"
                  onClick={() => setSourceMode((v) => !v)}
                >
                  {sourceMode() ? "Preview" : "Markdown"}
                </button>
              </Show>
              <button aria-label="Reload files" title="Reload files" disabled={refreshingFiles()} onClick={()=>void refreshFiles()}>
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M20 7v5h-5M4 17v-5h5"/><path d="M6.1 6.1A8 8 0 0 1 20 12M4 12a8 8 0 0 0 13.9 5.9"/></svg>
              </button>
              <button aria-label="Close files" onClick={() => setOpened(false)}>
                <Ic.CloseIcon size={14} />
              </button>
            </div>
            <Show when={search() !== null || choices().length}>
              <div class="file-search" role="search" aria-label="Search files">
                <button class="file-search-close" aria-label="Close file search" onClick={()=>{setSearch(null);setChoices([]);}}><Ic.CloseIcon size={14}/></button>
                <Show when={search() !== null}>
                  <input
                    ref={searchInput}
                    autocapitalize="off"
                    autocorrect="off"
                    spellcheck={false}
                    aria-label="Find file by name or path"
                    placeholder="Find file by name or path…"
                    value={search() ?? ""}
                    onInput={(e) => setSearch(e.currentTarget.value)}
                    onKeyDown={(e) => {
                      if (e.key === "Enter" && results().length)
                        openFile(results()[0]);
                    }}
                  />
                </Show>
                <div class="file-search-results">
                  <For each={choices().length ? choices() : results()}>
                    {(ref) => (
                      <button onClick={() => openFile(ref)}>
                        {ref.path}
                        <small>
                          {sources().find((s) => s.id === ref.source)?.label}
                        </small>
                      </button>
                    )}
                  </For>
                  <Show when={search() !== null && !results().length}>
                    <p>{search()?.trim()?"No results found":"Type a file name or path"}</p>
                  </Show>
                </div>
              </div>
            </Show>
            <Show when={goOpen()}>
              <Suspense>
                <FileGoToPath
                  ensureRoots={ensureRoots}
                  call={(source, op) => client.call(source, op)}
                  mountLocalRoot={(dir) => client.mountLocalRoot(dir)}
                  onAddSource={(src) =>
                    setSources((prev) =>
                      prev.some((s) => s.id === src.id) ? prev : [src, ...prev],
                    )
                  }
                  onOpenFile={(ref) => openFile(ref)}
                  onOpenFolder={openFolder}
                  onClose={() => setGoOpen(false)}
                />
              </Suspense>
            </Show>
            <div class="file-body">
              <Show
                when={panelTab() === "changes" && p.scope.mission?.id}
                fallback={
                  <>
              <Show when={tree()}>
                <nav class="file-tree" aria-label="File explorer">
                  <For each={sources()}>
                    {(root, index) => (
                      <section class="file-root" classList={{ "file-root-session": !!root.group }}>
                        <Show when={root.group && sources()[index() - 1]?.group !== root.group}>
                          <p class="file-group-label">{root.group === "later" ? "Later sessions" : "Earlier sessions"}</p>
                        </Show>
                        <button
                          class="file-source"
                          title={[root.label, root.machine, root.path]
                            .filter(Boolean)
                            .join(" · ")}
                          aria-expanded={expanded().includes(root.id + ":")}
                          onClick={() =>
                            setExpanded((xs) =>
                              xs.includes(root.id + ":")
                                ? xs.filter((x) => x !== root.id + ":")
                                : [...xs, root.id + ":"],
                            )
                          }
                        >
                          {expanded().includes(root.id + ":") ? (
                            <Ic.ChevronDown size={12} />
                          ) : (
                            <Ic.ChevronRight size={12} />
                          )}
                          <span class="file-root-icon">{root.id==='context'?<TreeIcon.FolderOpen size={16}/>:root.local?<Ic.LaptopIcon size={16}/>:<TreeIcon.Server size={16}/>}</span>
                          <span class="file-root-text"><span class="file-source-label">{root.group ? root.label : root.label.split(" · ")[0]}</span>
                          </span>
                        </button>
                        <Show when={!root.available}>
                          <p class="file-muted">Source unavailable</p>
                        </Show>
                        <Show
                          when={
                            root.available && expanded().includes(root.id + ":")
                          }
                        >
                          <div role="tree" class="file-root-children" aria-label={root.label.split(" · ")[0]}>
                            <Rows source={root.id} path="" depth={0} />
                          </div>
                        </Show>
                      </section>
                    )}
                  </For>
                  <Show when={!sources().length}>
                    <p class="file-muted">No file source is available.</p>
                  </Show>
                  <div
                    class="file-tree-resize"
                    role="separator"
                    aria-label="Resize file explorer"
                    onPointerDown={(e) => resize(e, true)}
                  />
                </nav>
              </Show>
              <div
                class="file-preview"
                classList={{ "file-preview-binary": !loading() && !!content()?.binary }}
                ref={viewer}
                onScroll={() => {
                  const t = selected();
                  if (t && viewer) t.scroll = viewer.scrollTop;
                }}
              >
                <ErrorToast
                  error={error()}
                  title="Couldn’t open files"
                  onDismiss={() => setError(undefined)}
                  action={{
                    label: "Retry",
                    run: () => {
                      setError(undefined);
                      rootPromise = undefined;
                      if (selected()) return readSelected();
                      return ensureRoots().catch((e) => setError(e instanceof Error ? e.message : String(e)));
                    },
                  }}
                />
                <Show when={placeholder()}>
                  <FileSkeleton />
                </Show>
                <Show when={!selected() && !error()}>
                  <div class="file-empty">
                    <button
                      onClick={() => {
                        setSearch("");
                        requestAnimationFrame(() => searchInput?.focus());
                      }}
                    >
                      Open File
                    </button>
                    <small>Read-only · ⌘P</small>
                    <Show when={missing()}>
                      {(path) => <small class="file-muted">{path()} no longer exists in this workspace.</small>}
                    </Show>
                  </div>
                </Show>
                <Show when={!loading() && content()}>
                  {(data) => (
                    <>
                      <Show when={!data().binary}><div class="file-provenance">
                        {
                          sources().find((s) => s.id === selected()?.source)
                            ?.label
                        }{" "}
                        · Read-only · {data().size.toLocaleString()} bytes
                        {data().modified
                          ? ` · Modified ${new Date(data().modified! * 1000).toLocaleString()}`
                          : ""}
                      </div></Show>
                      <Show when={data().truncated && !data().binary}>
                        <p class="file-muted file-truncated-row">
                          <span>Preview limited to 1 MiB.</span>
                          <button
                            class="s-btn file-binary-action file-inline-download"
                            classList={{
                              "is-downloading": !!activeDownload(),
                              "is-downloaded": isDownloaded(),
                            }}
                            style={
                              activeDownload()
                                ? {
                                    "--download-pct": `${Math.min(100, Math.round((activeDownload()!.received / Math.max(1, activeDownload()!.total)) * 100))}%`,
                                  }
                                : undefined
                            }
                            onClick={() => void (isLocalFile() ? revealFile() : download())}
                          >
                            {isLocalFile()
                              ? "Reveal in Finder"
                              : activeDownload()
                                ? `Downloading ${Math.min(100, Math.round((activeDownload()!.received / Math.max(1, activeDownload()!.total)) * 100))}% · ${formatBytesShort(activeDownload()!.received)} / ${formatBytesShort(activeDownload()!.total)}`
                                : isDownloaded()
                                  ? nativeInvoke() ? "Downloaded ✓ · Show in Finder" : "Downloaded ✓"
                                  : "Download full file"}
                          </button>
                        </p>
                      </Show>
                      <Show
                        when={!data().binary && !imageMime(selected()?.name ?? "")}
                        fallback={
                          <Show when={showImage() && imageMime(selected()?.name ?? "")} fallback={
                          <Show when={showPdf()} fallback={<div class="file-binary-state">
                            <div class="file-document-mark" aria-hidden="true"><Ic.FileIcon size={40} /><span>{selected()?.name.split(".").pop()?.slice(0, 8).toUpperCase() || "FILE"}</span></div>
                            <h3>{selected()?.name}</h3>
                            <div class="file-binary-details">{data().size < 1024 ? `${data().size} B` : data().size < 1048576 ? `${Math.round(data().size / 1024)} KB` : `${(data().size / 1048576).toFixed(1)} MB`}<span>·</span>{sources().find(s => s.id === selected()?.source)?.label}</div>
                            <Show when={imageMime(selected()?.name ?? "")}><button class="s-btn file-binary-action" onClick={() => setShowImage(true)}>View image</button></Show>
                            <p>{/\.pdf$/i.test(selected()?.name ?? "") || imageMime(selected()?.name ?? "") ? "View this document directly in Orb." : "Preview isn’t available for this file."}</p>
                            <Show when={/\.pdf$/i.test(selected()?.name ?? "")}><button class="s-btn file-binary-action" onClick={() => setShowPdf(true)}><Ic.FileIcon size={16} />View PDF</button></Show>
                            <button
                              class="s-btn file-binary-action"
                              classList={{
                                "is-downloading": !!activeDownload(),
                                "is-downloaded": isDownloaded(),
                              }}
                              style={
                                activeDownload()
                                  ? {
                                      "--download-pct": `${Math.min(100, Math.round((activeDownload()!.received / Math.max(1, activeDownload()!.total)) * 100))}%`,
                                    }
                                  : undefined
                              }
                              title={activeDownload() ? "Click to cancel download" : undefined}
                              onClick={() => void (isLocalFile() ? revealFile() : download())}
                            >
                              <Ic.FolderOpenIcon size={16} />
                              <span>
                                {isLocalFile()
                                  ? "Reveal in Finder"
                                  : activeDownload()
                                    ? `Downloading ${Math.min(100, Math.round((activeDownload()!.received / Math.max(1, activeDownload()!.total)) * 100))}% · ${formatBytesShort(activeDownload()!.received)} / ${formatBytesShort(activeDownload()!.total)}`
                                    : isDownloaded()
                                      ? nativeInvoke() ? "Downloaded ✓ · Show in Finder" : "Downloaded ✓"
                                      : "Download file"}
                              </span>
                            </button>
                            <Show when={data().modified}><small>Modified {new Date(data().modified! * 1000).toLocaleDateString(undefined, {day:"numeric", month:"short", year:"numeric"})}</small></Show>
                          </div>}>
                            <ErrorBoundary fallback={(err, reset) => (
                              <div class="file-binary" role="alert">
                                <p class="file-muted">
                                  {isStaleChunkError(err)
                                    ? "Orb was updated in the background — reload to load the PDF viewer."
                                    : `Couldn’t load PDF viewer. ${err instanceof Error ? err.message : String(err)}`}
                                </p>
                                <div style={{ display: "flex", gap: "8px", "justify-content": "center" }}>
                                  <button class="s-btn file-binary-action" onClick={() => { pdfRetryNonce += 1; pdfPreviewLazy.reset(); reset(); }}>Retry</button>
                                  <Show when={isStaleChunkError(err)}>
                                    <button class="s-btn file-binary-action" onClick={() => location.reload()}>Reload Orb</button>
                                  </Show>
                                </div>
                              </div>
                            )}>
                              <Suspense fallback={<p class="file-muted">Loading PDF viewer…</p>}>
                                <Show when={pdfPreviewLazy.Component()} keyed>
                                  {(PdfComp) => <PdfComp name={selected()?.name ?? "PDF"} load={loadPreviewBytes} close={() => setShowPdf(false)} />}
                                </Show>
                              </Suspense>
                            </ErrorBoundary>
                          </Show>}>
                            <Suspense fallback={<p class="file-muted">Loading image…</p>}>
                              <ImagePreview name={selected()?.name ?? "Image"} path={selected()?.path} load={loadPreviewBytes} close={() => setShowImage(false)} />
                            </Suspense>
                          </Show>
                        }
                      >
                        <FileReferenceContext.Provider
                          value={{
                            ...resolver,
                            resolve: (raw) => documentTarget(raw)?.resolve() ?? Promise.resolve([]),
                            async loadImage(raw) {
                              scopeKey();
                              const target = documentTarget(raw);
                              if (!target) return null;
                              const g = generation;
                              const url = await client.loadImage(target.path, target.resolve, target.source);
                              return g === generation ? url : null;
                            },
                          }}
                        >
                          <Show
                            when={
                              isMarkdownFile(selected()?.name ?? "") &&
                              !sourceMode()
                            }
                            fallback={
                              <ReadOnlySource
                                text={data().content ?? ""}
                                language={selected()?.name.endsWith(".lean")?"lean":undefined}
                                line={selected()?.line}
                              />
                            }
                          >
                            <MdView text={data().content ?? ""} editorial />
                          </Show>
                        </FileReferenceContext.Provider>
                      </Show>
                    </>
                  )}
                </Show>
              </div>
                  </>
                }
              >
                <Suspense fallback={<div class="file-preview"><FileSkeleton /></div>}>
                  <DiffViewer
                    missionId={p.scope.mission!.id}
                    cwd={
                      localBinding(p.scope.mission!.id)?.cwd ??
                      p.scope.mission!.working_directory ??
                      undefined
                    }
                  />
                </Suspense>
              </Show>
            </div>
            <Show when={notice()}>
              <div class="file-muted">{notice()}</div>
            </Show>
          </aside>
        </Show>
      </FileReferenceContext.Provider>
    </PanelContext.Provider>
    </SidePanelContext.Provider>
  );
}

