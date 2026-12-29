import {
  requestHighlight,
  requestMarkdownParse,
  warmHighlight,
  type WorkerMarkdownFormula,
  type WorkerMarkdownResult,
} from "./codeHighlightClient";
import { CodeBlock } from "./CodeBlock";
import { FileReference, FileReferenceText } from "./fileReferenceContext";
import { For, Index, Show, lazy, Suspense, ErrorBoundary, createEffect, onCleanup, createMemo, createSignal, type JSX } from "solid-js";
import { openExternalUrl } from "./api";
import { timed } from "./diagnostics";
import { swallow } from "./log";
import * as Ic from "./icons";
import {
  createIncrementalMarkdown,
  isMermaidLang,
  markdownText as markdownTextAst,
  parseInlineAst,
  splitWebLinks,
  parseMarkdownRaw,
  safeHref,
  type Block,
  type IncrementalMarkdownParser,
  type InlineNode,
  type ListItem,
} from "./markdownAst";

const MermaidBlock = lazy(() => import("./MermaidBlock").then(m => ({ default: m.MermaidBlock })));
const WorkspaceImage = lazy(() => import("./WorkspaceImage").then(m => ({ default: m.WorkspaceImage })));

export { safeHref, type Block, type IncrementalMarkdownParser, type InlineNode, type ListItem };

/**
 * Source-vs-preview for Markdown file views, shared by every one of them so ⌘/
 * works the same on a local demo file and on a core-hosted reference file. It
 * is module-level rather than per-view because the shortcut is handled once, at
 * the window, and the mode is a user preference that should survive switching
 * between files.
 */
const [mdSource, setMdSource] = createSignal(false);
export { mdSource, setMdSource };
export const toggleMdSource = () => setMdSource((on) => !on);

/** True for Markdown files rendered in editorial preview mode (.md, .mdx, .markdown). */
export function isMarkdownFile(path: string): boolean {
  return /\.(mdx?|markdown)$/i.test(path);
}

// Rendered formulas by source: a transcript row that remounts while scrolling
// reuses the markup instead of running KaTeX again in that frame.
const formulas = new Map<string, string>();
const [formulaVersion, setFormulaVersion] = createSignal(0);

// KaTeX (~255 kB) loads on the first formula instead of at startup; until then
// a formula shows its source (or worker-precomputed KaTeX HTML once seeded).
type Katex = typeof import("./katexRender");
const [katex, setKatex] = createSignal<Katex>();
let katexLoad: Promise<void> | undefined;
export function loadKatex(): Promise<void> {
  return (katexLoad ??= import("./katexRender").then((m) => {
    setKatex(() => m);
  }, swallow("markdown.katex")));
}

export function seedRenderedFormulas(items: ReadonlyArray<WorkerMarkdownFormula>): void {
  if (!items.length) return;
  let added = false;
  for (const { key, html } of items) {
    if (!formulas.has(key)) added = true;
    formulas.delete(key);
    formulas.set(key, html);
    if (formulas.size > 1500) formulas.delete(formulas.keys().next().value!);
  }
  // Ensure KaTeX stylesheet + copy-tex copy handler are active on the document.
  void loadKatex();
  if (added) setFormulaVersion((v) => v + 1);
}

function renderFormula(text: string, display: boolean): string | undefined {
  formulaVersion();
  const key = `${display ? "D" : "I"}${text}`;
  let html = formulas.get(key);
  if (html !== undefined) {
    formulas.delete(key);
    formulas.set(key, html);
    return html;
  }
  const k = katex();
  if (!k) {
    void loadKatex();
    return undefined;
  }
  html = k.renderKatex(text, display);
  if (text.length < 4000) {
    formulas.set(key, html);
    if (formulas.size > 1500) formulas.delete(formulas.keys().next().value!);
  }
  return html;
}

function MathFormula(p: { text: string; display?: boolean }) {
  const html = createMemo(() => renderFormula(p.text, !!p.display));
  return (
    <Show
      when={html()}
      fallback={
        <span class={p.display ? "md-math-block md-math-pending" : "md-math-inline md-math-pending"}>{p.text}</span>
      }
    >
      {(markup) => <span class={p.display ? "md-math-block" : "md-math-inline"} innerHTML={markup()} />}
    </Show>
  );
}

/** A share Core could not copy (the agent's file was gone or refused). */
function UnavailableFile(p: { label: string; path: string }) {
  return (
    <span class="md-file-unavailable" title={p.path} role="note">
      <Ic.FileIcon size={14} />
      <span>{p.label}</span>
      <small>File no longer available</small>
    </span>
  );
}

function WebLink(p: { href: string; children: JSX.Element }) {
  // WPE can start a native URL drag on a small trackpad slip and leave the arrow over a link.
  return <a href={p.href} draggable={false} onDblClick={e => e.stopPropagation()} onClick={e => {
    e.preventDefault();
    e.stopPropagation();
    void openExternalUrl(p.href);
  }}>{p.children}</a>;
}

export function LinkedProse(p: { text: string }) {
  return <>{splitWebLinks(p.text).map(n => n.t === "autolink"
    ? <WebLink href={n.href}>{n.href}</WebLink>
    : n.t === "ref_text" ? n.text : "")}</>;
}

export function renderInlineAst(nodes: InlineNode[]): JSX.Element[] {
  return nodes.map((n): JSX.Element => {
    switch (n.t) {
      case "text":
        return n.text;
      case "ref_text":
        return <FileReferenceText text={n.text} />;
      case "autolink":
        return <WebLink href={n.href}>{n.href}</WebLink>;
      case "strong":
        return <strong>{renderInlineAst(n.children)}</strong>;
      case "em":
        return <em>{renderInlineAst(n.children)}</em>;
      case "code":
        return n.linkRef ? (
          <FileReference raw={n.text}>
            <code>{n.text}</code>
          </FileReference>
        ) : (
          <code>{n.text}</code>
        );
      case "link":
        return <WebLink href={n.href}>{renderInlineAst(n.children)}</WebLink>;
      case "file_link":
        return <FileReference raw={n.raw} link>{renderInlineAst(n.children)}</FileReference>;
      case "file_ref":
        return <FileReference raw={n.raw} link>{n.label}</FileReference>;
      case "unavailable_file":
        return <UnavailableFile label={n.label} path={n.path} />;
      case "workspace_img":
        return (
          <Suspense fallback={<span class="md-workspace-image-missing" aria-busy="true">{n.alt || n.path}</span>}>
            <WorkspaceImage path={n.path} alt={n.alt} />
          </Suspense>
        );
      case "ext_img":
        return <img class="md-image" src={n.src} alt={n.alt} loading="lazy" referrerPolicy="no-referrer" />;
      case "math":
        return <MathFormula text={n.text} display={n.display} />;
    }
  });
}

function inline(text: string, preParsed?: InlineNode[], pendingWorker?: boolean): JSX.Element[] {
  if (preParsed) return renderInlineAst(preParsed);
  if (pendingWorker) return [text];
  return renderInlineAst(parseInlineAst(text, true));
}

export function parseMarkdown(src: string): Block[] {
  return timed("markdown", () => parseMarkdownRaw(src));
}

export function markdownText(source: string): string {
  return markdownTextAst(source, parseMarkdown);
}

export function incrementalMarkdown(): IncrementalMarkdownParser {
  return createIncrementalMarkdown(parseMarkdown);
}

function renderReactiveListItems(
  kind: "ul" | "ol",
  block: () => Extract<Block, { t: "ul" | "ol" }>,
  compact?: boolean,
  pendingWorker: () => boolean = () => false,
): JSX.Element {
  const renderItem = (it: () => string | ListItem, idx: number): JSX.Element => {
    const content = createMemo(() => {
      const cur = it();
      const preInl = block().inl?.[idx];
      return typeof cur === "string" ? inline(cur, preInl, pendingWorker()) : inline(cur.text, cur.inl ?? preInl, pendingWorker());
    });
    return (
      <li>
        {content()}
        <Show when={(typeof it() === "string" ? undefined : (it() as ListItem).sub)?.length}>
          <Index each={typeof it() === "string" ? [] : ((it() as ListItem).sub ?? [])}>
            {(sub) => renderBlockSlot(sub, compact, pendingWorker)}
          </Index>
        </Show>
      </li>
    );
  };
  return kind === "ol" ? (
    <ol start={(block() as Extract<Block, { t: "ol" }>).start}>
      <Index each={block().items}>{(item, idx) => renderItem(item, idx)}</Index>
    </ol>
  ) : (
    <ul>
      <Index each={block().items}>{(item, idx) => renderItem(item, idx)}</Index>
    </ul>
  );
}

function renderBlockSlot(block: () => Block, compact?: boolean, pendingWorker: () => boolean = () => false): JSX.Element {
  const kind = createMemo(() => {
    const b = block();
    if (b.t === "pre") return isMermaidLang(b.lang) ? "pre:mermaid" : "pre:code";
    if (b.t === "h") return `h:${b.n}`;
    return b.t;
  });
  return (
    <Show when={kind()} keyed>
      {(k) => {
        if (k === "hr") return <hr />;
        if (k === "math") {
          const m = () => block() as Extract<Block, { t: "math" }>;
          return <MathFormula text={m().text} display />;
        }
        if (k === "pre:code") {
          const pre = () => block() as Extract<Block, { t: "pre" }>;
          return <CodeBlock text={pre().text} lang={pre().lang} streaming={Boolean(pre().open)} />;
        }
        if (k === "pre:mermaid") {
          const pre = () => block() as Extract<Block, { t: "pre" }>;
          const source = () => <CodeBlock text={pre().text} lang="" streaming={Boolean(pre().open)} />;
          return <ErrorBoundary fallback={() => <><div role="note">Couldn't load diagram. Showing source.</div>{source()}</>}>
            <Suspense fallback={source()}><MermaidBlock text={pre().text} complete={!pre().open} /></Suspense>
          </ErrorBoundary>;
        }
        if (k === "p" || k.startsWith("h:")) {
          // A tail reparse can allocate fresh blocks for unchanged prose.
          // Replacing inline nodes would truncate a native selection at the first emphasis.
          const prose = createMemo(() => block() as Extract<Block, { t: "p" | "h" }>, undefined, {
            equals: (a, b) => a.text === b.text && !!a.inl === !!b.inl,
          });
          const content = () => inline(prose().text, prose().inl, pendingWorker());
          if (k === "p") return <p>{content()}</p>;
          if (k === "h:1") return <h1>{content()}</h1>;
          if (k === "h:2") return <h2>{content()}</h2>;
          return <h3 data-md-heading-level={k.slice(2)}>{content()}</h3>;
        }
        if (k === "ul" || k === "ol") {
          return renderReactiveListItems(k, () => block() as Extract<Block, { t: "ul" | "ol" }>, compact, pendingWorker);
        }
        if (k === "table") {
          const tbl = () => block() as Extract<Block, { t: "table" }>;
          return (
            <div class="md-table-wrap">
              <table>
                <Show when={tbl().heads.some((h) => h !== "")}>
                  <thead>
                    <tr>
                      <Index each={tbl().heads}>
                        {(h, i) => (
                          <th style={{ "text-align": tbl().aligns[i] ?? "left" }}>
                            {inline(h(), tbl().headInl?.[i], pendingWorker())}
                          </th>
                        )}
                      </Index>
                    </tr>
                  </thead>
                </Show>
                <tbody>
                  <Index each={tbl().rows}>
                    {(row, rIdx) => (
                      <tr>
                        <Index each={row()}>
                          {(c, i) => (
                            <td style={{ "text-align": tbl().aligns[i] ?? "left" }}>
                              {inline(c(), tbl().rowInl?.[rIdx]?.[i], pendingWorker())}
                            </td>
                          )}
                        </Index>
                      </tr>
                    )}
                  </Index>
                </tbody>
              </table>
            </div>
          );
        }
        const q = () => block() as Extract<Block, { t: "quote" }>;
        const subBlocks = createMemo(() => q().sub ?? parseMarkdown(q().text));
        return (
          <blockquote>
            <div class={`md ${compact ? "md-compact" : ""}`}>
              <Index each={subBlocks()}>{(sub) => renderBlockSlot(sub, compact, pendingWorker)}</Index>
            </div>
          </blockquote>
        );
      }}
    </Show>
  );
}

// Parsed blocks of recently shown messages: rows that remount while a long
// transcript scrolls skip re-parsing. Bounded by both entry count and source chars.
const parsedMessages = new Map<string, Block[]>();
let parsedMessageChars = 0;
const MAX_PARSED_MESSAGES = 500;
const MAX_PARSED_MESSAGE_CHARS = 4_000_000;
const WORKER_DEFER_THRESHOLD_CHARS = 4_096;

export function parsedMarkdownCacheStatsForTest(): { size: number; chars: number; has: (text: string) => boolean } {
  return {
    size: parsedMessages.size,
    chars: parsedMessageChars,
    has: (text: string) => parsedMessages.has(text),
  };
}

export function seedParsedMarkdown(text: string, blocks: Block[], renderedFormulas?: ReadonlyArray<WorkerMarkdownFormula>): void {
  if (renderedFormulas?.length) seedRenderedFormulas(renderedFormulas);
  rememberParsedMessage(text, blocks);
}

function rememberParsedMessage(text: string, blocks: Block[]) {
  if (!text || text.length >= 50_000) return;
  if (blocks.some((b) => b.t === "pre" && b.open)) return;
  if (parsedMessages.has(text)) {
    parsedMessages.delete(text);
  } else {
    parsedMessageChars += text.length;
  }
  parsedMessages.set(text, blocks);
  while (parsedMessages.size > MAX_PARSED_MESSAGES || (parsedMessages.size > 1 && parsedMessageChars > MAX_PARSED_MESSAGE_CHARS)) {
    const oldest = parsedMessages.keys().next().value!;
    parsedMessages.delete(oldest);
    parsedMessageChars = Math.max(0, parsedMessageChars - oldest.length);
  }
}

export function applyWorkerMarkdownResult(text: string, res: WorkerMarkdownResult): Block[] | null {
  if (res.formulas.length > 0) seedRenderedFormulas(res.formulas);
  if (res.blocks) {
    rememberParsedMessage(text, res.blocks);
    return res.blocks;
  }
  return null;
}

export function warmMarkdownText(text: string): void {
  if (!text || text.length >= 50_000) return;
  const hit = parsedMessages.get(text);
  if (hit) {
    parsedMessages.delete(text);
    parsedMessages.set(text, hit);
    for (const b of hit) {
      if (b.t === "pre" && !b.open && b.lang && !isMermaidLang(b.lang)) {
        warmHighlight(b.text, b.lang);
      }
    }
    return;
  }
  if (typeof Worker !== "undefined") {
    requestMarkdownParse(text, (res) => {
      applyWorkerMarkdownResult(text, res);
    });
    return;
  }
  const blocks = incrementalMarkdown()(text);
  rememberParsedMessage(text, blocks);
}

export function warmTranscriptMarkdown(items: ReadonlyArray<{ kind: string; text?: string; live?: boolean }>): void {
  if (!items.length || typeof window === "undefined") return;
  const texts: string[] = [];
  const seen = new Set<string>();
  const limit = typeof Worker !== "undefined" ? 30 : 6;
  for (let i = items.length - 1; i >= 0 && texts.length < limit; i--) {
    const item = items[i];
    if (item.kind === "text" && !item.live && item.text && item.text.length < 50_000 && !seen.has(item.text)) {
      seen.add(item.text);
      texts.push(item.text);
    }
  }
  if (!texts.length) return;
  if (typeof Worker !== "undefined") {
    // Dispatch immediately to the worker so AST, Prism, and KaTeX caches are warm before mount/scroll.
    for (const text of texts) warmMarkdownText(text);
    return;
  }
  const run = () => {
    for (const text of texts) warmMarkdownText(text);
  };
  const ric = (window as Window & { requestIdleCallback?: (cb: () => void, opts?: { timeout: number }) => number })
    .requestIdleCallback;
  if (typeof ric === "function") ric(run, { timeout: 120 });
  else setTimeout(run, 16);
}

export function MdView(p: { text: string; compact?: boolean; searchable?: boolean; editorial?: boolean }) {
  const parse = incrementalMarkdown();
  let mountText: string | undefined;
  let sawMultipleTexts = false;
  const [workerParsed, setWorkerParsed] = createSignal<{ text: string; blocks: Block[]; settled: boolean } | null>(null);

  const shouldDeferInlineToWorker = (text: string): boolean => {
    if (typeof Worker === "undefined") return false;
    if (text.length < WORKER_DEFER_THRESHOLD_CHARS || text.length >= 50_000) return false;
    const cached = parsedMessages.get(text);
    if (cached && cached.every((b) => b.hydrated === true)) return false;
    if (workerParsed()?.text === text) return false;
    // Live streaming updates mutate `p.text` incrementally; keep the incremental O(tail) scanner for streams.
    if (sawMultipleTexts) return false;
    return true;
  };

  createEffect(() => {
    const text = p.text;
    if (!shouldDeferInlineToWorker(text)) return;
    const cancel = requestMarkdownParse(text, (res) => {
      const resolved = applyWorkerMarkdownResult(text, res) ?? parse(text);
      rememberParsedMessage(text, resolved);
      setWorkerParsed({ text, blocks: resolved, settled: true });
    });
    onCleanup(cancel);
  });

  const resolvedState = createMemo<{ blocks: Block[]; pendingInline: boolean }>(() => {
    const text = p.text;
    if (mountText === undefined) mountText = text;
    else if (text !== mountText) sawMultipleTexts = true;

    const asyncHit = workerParsed();
    if (asyncHit && asyncHit.text === text) {
      return { blocks: asyncHit.blocks, pendingInline: false };
    }
    const hit = parsedMessages.get(text);
    if (hit) {
      parsedMessages.delete(text);
      parsedMessages.set(text, hit);
      return { blocks: hit, pendingInline: shouldDeferInlineToWorker(text) };
    }

    const out = parse(text);
    const pendingInline = shouldDeferInlineToWorker(text);
    if (!pendingInline && !sawMultipleTexts) {
      rememberParsedMessage(text, out);
    }
    return { blocks: out, pendingInline };
  });

  const blocks = () => resolvedState().blocks;
  const pendingInline = createMemo(() => resolvedState().pendingInline);

  return (
    <div
      class={`md${p.compact ? " md-compact" : ""}${p.editorial ? " md-editorial" : ""}`}
      data-find-message={p.searchable ? "" : undefined}
    >
      <Index each={blocks()}>{(b) => renderBlockSlot(b, p.compact, pendingInline)}</Index>
    </div>
  );
}

function hlInline(text: string): JSX.Element[] {
  const out: JSX.Element[] = [];
  const re =
    /(\*\*)(.+?)(\*\*)|(\[)((?:`[^`\n]*`|[^\]`\n])+)(\]\()(<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)(\))|(`)([^`]+)(`)/g;
  let last = 0;
  for (let m = re.exec(text); m; m = re.exec(text)) {
    if (m.index > last) out.push(text.slice(last, m.index));
    if (m[1])
      out.push(
        <>
          <span class="md-p">{m[1]}</span>
          <strong>{m[2]}</strong>
          <span class="md-p">{m[3]}</span>
        </>,
      );
    else if (m[9])
      out.push(
        <>
          <span class="md-p">{m[9]}</span>
          <span class="md-code">{m[10]}</span>
          <span class="md-p">{m[11]}</span>
        </>,
      );
    else
      out.push(
        <>
          <span class="md-p">{m[4]}</span>
          <span class="md-link">{m[5]}</span>
          <span class="md-p">{m[6]}</span>
          <span class="md-link">{m[7]}</span>
          <span class="md-p">{m[8]}</span>
        </>,
      );
    last = m.index + m[0].length;
  }
  if (last < text.length) out.push(text.slice(last));
  return out;
}

function hlLine(line: string): JSX.Element {
  const h = /^(#{1,6})(\s)(.*)$/.exec(line);
  if (h)
    return (
      <>
        <span class="md-p">
          {h[1]}
          {h[2]}
        </span>
        <span class="md-h">{h[3]}</span>
      </>
    );
  if (line.startsWith("```")) return <span class="md-fence">{line}</span>;
  if (/^ *[-*+]\s/.test(line)) {
    const m = /^( *[-*+]\s+)(.*)$/.exec(line)!;
    return (
      <>
        <span class="md-p">{m[1]}</span>
        {hlInline(m[2])}
      </>
    );
  }
  if (/^ *\d+\.\s/.test(line)) {
    const m = /^( *\d+\.\s+)(.*)$/.exec(line)!;
    return (
      <>
        <span class="md-p">{m[1]}</span>
        {hlInline(m[2])}
      </>
    );
  }
  if (line.startsWith("> "))
    return (
      <>
        <span class="md-p">{"> "}</span>
        {hlInline(line.slice(2))}
      </>
    );
  return <>{hlInline(line)}</>;
}

export function MdSource(p: { text: string; onInput: (t: string) => void; readOnly?: boolean }) {
  let pre!: HTMLPreElement;
  let ta!: HTMLTextAreaElement;
  const lines = createMemo(() => p.text.split("\n"));
  // The highlighted layer has no scrollbar of its own: it follows the textarea
  // on both axes. Horizontal matters even though both layers wrap, because a
  // single unbreakable run (a long URL, a wide table row) still overflows.
  const sync = () => {
    if (!pre || !ta) return;
    pre.scrollTop = ta.scrollTop;
    pre.scrollLeft = ta.scrollLeft;
  };
  return (
    <div class="md-src">
      <pre ref={pre} class="md-hl" aria-hidden>
        <For each={lines()}>
          {(ln, i) => (
            <>
              {hlLine(ln)}
              {i() < lines().length - 1 ? "\n" : p.text.endsWith("\n") ? "\n" : null}
            </>
          )}
        </For>
      </pre>
      <textarea
        ref={ta}
        class="md-ta"
        readOnly={p.readOnly}
        value={p.text}
        autocapitalize="off"
        autocorrect="off"
        spellcheck={false}
        onScroll={sync}
        onInput={(e) => {
          p.onInput(e.currentTarget.value);
          // Typing at the bottom scrolls the textarea to keep the caret in
          // view; re-sync so the layer beneath follows even if that happened
          // without a scroll event.
          sync();
        }}
      />
    </div>
  );
}

/** The same syntax presentation as the editor, without a writable textarea. */
export function ReadOnlySource(p: { text: string; line?: number; language?: string }) {
  const [highlighted, setHighlighted] = createSignal<string[] | null>(null);
  createEffect(() => {
    const text = p.text,
      language = p.language;
    setHighlighted(null);
    if (!language || typeof Worker === "undefined") return;
    const cancel = requestHighlight(text, language, (html) => setHighlighted(html ? highlightedLines(html) : null));
    onCleanup(cancel);
  });
  return (
    <div class="file-source-code">
      <For each={p.text.split("\n")}>
        {(line, i) => (
          <div data-line={i() + 1} class={p.line === i() + 1 ? "highlight" : ""}>
            <span class="file-line-number">{i() + 1}</span>
            <Show when={highlighted()?.[i()]} fallback={<code>{p.language ? line || " " : hlLine(line) || " "}</code>}>
              {(html) => <code innerHTML={html()} />}
            </Show>
          </div>
        )}
      </For>
    </div>
  );
}

/** Reopen multiline token spans on each row without losing their lexical context. */
export function highlightedLines(html: string): string[] {
  const lines: string[] = [],
    stack: string[] = [];
  let current = "";
  for (const token of html.match(/<\/?span\b[^>]*>|\n|[^<\n]+|</g) ?? []) {
    if (token === "\n") {
      lines.push(current + "</span>".repeat(stack.length));
      current = stack.join("");
      continue;
    }
    if (token.startsWith("<span")) stack.push(token);
    else if (token === "</span>") stack.pop();
    current += token;
  }
  lines.push(current + "</span>".repeat(stack.length));
  return lines;
}
