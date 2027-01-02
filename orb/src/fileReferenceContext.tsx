import { swallow } from "./log";
import {
  createContext,
  useContext,
  For,
  Show,
  createSignal,
  createEffect,
  onMount,
  onCleanup,
  type JSX,
} from "solid-js";
import {
  parseFileTarget,
  splitFileReferences,
  type FileRef,
} from "./fileResources";
import * as Ic from "./icons";
export interface ReferenceResolver {
  loadImage?: (path: string) => Promise<string | null>;
  /** `fresh` drops a cached answer, so a retry sees a file the agent wrote since. */
  resolve: (raw: string, fresh?: boolean, link?: boolean) => Promise<FileRef[]>;
  open: (refs: FileRef[]) => void;
  search: (query: string) => void;
  /** Saves the file to this computer, fetched from the machine that keeps the workspace. */
  download?: (ref: FileRef) => Promise<void>;
}
export const FileReferenceContext = createContext<ReferenceResolver>();
/** A file the agent named. Prose mentions become links only once they resolve; an explicit
 * Markdown link (`link`) always reads as a link, with a download button when the resolver can
 * save files, and says inline when the file is missing or refused. Never a `file:` href. */
export function FileReference(p: { raw: string; link?: boolean; children?: JSX.Element }) {
  const resolver = useContext(FileReferenceContext);
  const target = () => parseFileTarget(p.raw, p.link);
  const [matches, setMatches] = createSignal<FileRef[]>([]);
  const [checked, setChecked] = createSignal(false);
  const [busy, setBusy] = createSignal(false);
  const [failure, setFailure] = createSignal<{ message: string; retry: () => void }>();
  let el: HTMLSpanElement | undefined;
  const [visible, setVisible] = createSignal(false);
  onMount(() => {
    if (typeof IntersectionObserver === "undefined") {
      setVisible(true);
      return;
    }
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          observer.disconnect();
          setVisible(true);
        }
      },
      { rootMargin: "200px" },
    );
    observer.observe(el!);
    onCleanup(() => observer.disconnect());
  });
  createEffect(() => {
    const raw = p.raw;
    setMatches([]);
    setChecked(false);
    setFailure(undefined);
    if (!resolver || !visible() || !target()) return;
    let cancelled = false;
    void (p.link ? resolver.resolve(raw) : resolver.resolve(raw, false, false))
      .then((r) => {
        if (!cancelled) setMatches(r);
        if (!cancelled) setChecked(true);
      })
      .catch(swallow("fileReference.resolve"));
    onCleanup(() => {
      cancelled = true;
    });
  });
  const resolved = () => matches().length > 0;
  /** An explicit link to a path Orb can look up: clickable before (and even without) a match. */
  const linked = () => !!p.link && !!resolver && !!target();
  const active = () => resolved() || linked();
  const missing = "Not found in this mission's workspace";
  /** The current matches, or a fresh lookup when there are none yet. */
  async function refs(): Promise<FileRef[]> {
    if (resolved()) return matches();
    const found = (await (p.link ? resolver?.resolve(p.raw, true) : resolver?.resolve(p.raw, true, false))) ?? [];
    setMatches(found);
    setChecked(true);
    return found;
  }
  async function run(action: (found: FileRef[]) => Promise<void> | void) {
    if (busy()) return;
    setBusy(true);
    setFailure(undefined);
    try {
      const found = await refs();
      if (!found.length) throw new Error(missing);
      await action(found);
    } catch (error) {
      setFailure({ message: error instanceof Error ? error.message : String(error), retry: () => void run(action) });
    } finally {
      setBusy(false);
    }
  }
  const openFile = () => {
    if (!resolved()) return void run((found) => resolver?.open(found));
    setFailure(undefined);
    resolver?.open(matches());
  };
  const download = () => void run((found) => resolver?.download?.(found[0]));
  return (
    <>
      <span
        ref={el}
        class={resolved() ? "file-reference" : linked() ? "file-reference file-link-unresolved" : undefined}
        role={active() ? "button" : undefined}
        tabIndex={active() ? 0 : undefined}
        title={
          resolved()
            ? matches()
                .map((r) => `${r.source}: ${r.path}`)
                .join("\n")
            : linked()
              ? checked() ? `${target()!.path}\n${missing}` : target()!.path
              : undefined
        }
        onClick={() => {
          if (active() && !window.getSelection()?.toString()) openFile();
        }}
        onKeyDown={(e) => {
          if (active() && (e.key === "Enter" || e.key === " ")) {
            e.preventDefault();
            openFile();
          }
        }}
        onContextMenu={(e) => {
          if (resolver && /…|\.\.\./.test(p.raw)) {
            e.preventDefault();
            resolver.search(p.raw.split("/").at(-1) ?? p.raw);
          }
        }}
      >
        {p.children ?? p.raw}
      </span>
      <Show when={linked() && resolver?.download}>
        <button
          type="button"
          class="file-link-download"
          classList={{ "is-busy": busy() }}
          aria-label={`Download ${target()!.path.split("/").at(-1)}`}
          title={busy() ? "Downloading…" : "Download to this computer"}
          aria-busy={busy() || undefined}
          onClick={download}
        >
          <Ic.DownloadIcon size={13} />
        </button>
      </Show>
      <Show when={failure()}>
        {(f) => (
          <span class="file-link-error" role="alert">
            {f().message}
            <button type="button" class="file-link-retry" onClick={() => f().retry()}>Retry</button>
          </span>
        )}
      </Show>
    </>
  );
}
export function FileReferenceText(p: { text: string }) {
  const resolver = useContext(FileReferenceContext);
  return (
    <>
      {resolver ? (
        <For each={splitFileReferences(p.text)}>
          {(part) =>
            part.target ? <FileReference raw={part.text} /> : part.text
          }
        </For>
      ) : (
        p.text
      )}
    </>
  );
}
