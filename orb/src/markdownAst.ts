import { anyOpeningFence, closesFence, normalizeGluedFences, openingFence, splitGluedFence, type CodeFence } from "./codeFences";
import { orbKernelScratchSliceStep, orbWireStreamSliceStep } from "./orbKernel";
import { normalizeLoosePipeTables } from "./pipeTables";
import { RICH_TAG, expandMediaLines, hasRichTagSyntax, mediaLineTag, parseRichTag, richTagSpan } from "./richTags";

/** Fenced languages rendered as diagrams. */
export const isMermaidLang = (lang: string) => /^\s*mermaid\s*$/i.test(lang);

/** Only http(s)/mailto links are rendered as real links; anything else
 * (javascript:, data:, file:) is neutralised so markdown from a mission
 * transcript cannot run script in the webview. A `file://`, absolute or relative
 * target becomes a `file_link` node instead: Orb looks it up in the mission's
 * workspace through its file API and never hands the webview a `file:` href. */
export function safeHref(raw: string): string | null {
  return /^(https?:|mailto:)/i.test(raw.trim()) ? raw.trim() : null;
}

/** Pure file:// URL unwrapping shared by main thread and Markdown worker. */
export function normalizeMarkdownFileUrl(raw: string): string {
  const trimmed = raw.trim();
  if (!/^file:/i.test(trimmed)) return trimmed;
  try {
    const url = new URL(trimmed);
    if (url.hostname && url.hostname !== "localhost") return trimmed;
    return decodeURIComponent(url.pathname).replace(/^\/([a-z]:\/)/i, "$1") + url.hash;
  } catch {
    return trimmed;
  }
}

/** The target of a link or image, without its angle brackets and optional title. */
function linkTarget(raw: string): string {
  const target = raw.trim().replace(/\s+(?:"[^"]*"|'[^']*')$/, "");
  return target.startsWith("<") && target.endsWith(">") ? target.slice(1, -1) : target;
}

/** File URLs go through Orb's scoped file resolver, never webview navigation. */
export function fileLinkTarget(target: string): string {
  if (/^file:/i.test(target)) return normalizeMarkdownFileUrl(target);
  // A relative target is a URL too: `my%20report.md` names "my report.md".
  try {
    return decodeURIComponent(target).trim();
  } catch {
    return target.trim();
  }
}

export type InlineNode =
  | { t: "text"; text: string }
  | { t: "ref_text"; text: string }
  | { t: "autolink"; href: string }
  | { t: "strong"; children: InlineNode[] }
  | { t: "em"; children: InlineNode[] }
  | { t: "code"; text: string; linkRef: boolean }
  | { t: "link"; href: string; children: InlineNode[] }
  | { t: "file_link"; raw: string; children: InlineNode[] }
  | { t: "file_ref"; raw: string; label: string }
  | { t: "unavailable_file"; path: string; label: string }
  | { t: "workspace_img"; path: string; alt: string }
  | { t: "ext_img"; src: string; alt: string }
  | { t: "math"; text: string; display: boolean };

function plainInlineAst(text: string, links: boolean): InlineNode[] {
  text = text.replace(/\\([\\`*_[\]{}()#+.!|>$-])/g, "$1");
  if (!links) return text ? [{ t: "text", text }] : [];
  return splitWebLinks(text);
}

/** Split plain prose without interpreting Markdown or changing pasted characters. */
export function splitWebLinks(text: string): InlineNode[] {
  const result: InlineNode[] = [];
  const pattern = /https?:\/\/[^\s<>"`]+/gi;
  let last = 0;
  for (const match of text.matchAll(pattern)) {
    let href = match[0].replace(/[.,;:!?\u2026'’»]+$/, "");
    for (const [open, close] of [
      ["(", ")"],
      ["[", "]"],
      ["{", "}"],
    ]) {
      while (href.endsWith(close) && href.split(close).length > href.split(open).length) href = href.slice(0, -1);
    }
    href = href.replace(/[.,;:!?\u2026'’»]+$/, "");
    try {
      if (!new URL(href).hostname) continue;
    } catch {
      continue;
    }
    const start = match.index!;
    if (start > last) result.push({ t: "ref_text", text: text.slice(last, start) });
    result.push({ t: "autolink", href });
    last = start + href.length;
  }
  if (last < text.length) result.push({ t: "ref_text", text: text.slice(last) });
  return result;
}

/** `<image>`/`<file>` tags are taken before any other inline syntax so their
 * quoted paths are never read as emphasis, code or links. */
export function parseInlineAst(text: string, links = true): InlineNode[] {
  if (!links || !hasRichTagSyntax(text)) return inlineMarkdownAst(text, links);
  const out: InlineNode[] = [];
  let last = 0;
  for (const m of text.matchAll(new RegExp(RICH_TAG.source, "gi"))) {
    const tag = parseRichTag(m[1], m[2], m[3], richTagSpan(m[0], m[1], m[2], m.index!, text.length));
    if (!tag) continue;
    if (m.index! > last) out.push(...inlineMarkdownAst(text.slice(last, m.index), links));
    out.push(
      tag.unavailable
        ? { t: "unavailable_file", label: tag.label, path: tag.path }
        : tag.type === "image"
          ? { t: "workspace_img", path: tag.path, alt: tag.label }
          : { t: "file_ref", raw: tag.path, label: tag.label },
    );
    last = m.index! + m[0].length;
  }
  if (last < text.length) out.push(...inlineMarkdownAst(text.slice(last), links));
  return out;
}

function inlineMarkdownAst(text: string, links = true): InlineNode[] {
  const out: InlineNode[] = [];
  const pattern =
    /(?<![\\*])\*\*(?=\S)(?:\[(?:`[^`\n]*`|[^\]`\n])+\]\((?:<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|`[^`\n]*`|[^`*\n]|\*(?!\*))*?(?<=\S)\*\*|(?<![\\*])\*(?!\*)(?=\S)(?:\[(?:`[^`\n]*`|[^\]`\n])+\]\((?:<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|`[^`\n]*`|[^`*\n])+?(?<=\S)\*(?!\*)|!\[([^\]]*)\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|(?<![\\!])\[(?:`[^`\n]*`|[^\]`\n])+\]\((?:<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|`[^`]*`|\\\((.+?)\\\)|(?<![\\$])\$\$([^\n]+?)\$\$(?!\$)|(?<![\w\\$])\$(?![\s$])([^$\n]+?)(?<!\s)\$(?![\w$])/g;
  let last = 0;
  for (const match of text.matchAll(pattern)) {
    if (match.index! > last) out.push(...inlineTextAst(text.slice(last, match.index), links));
    if (match[0].startsWith("**")) out.push({ t: "strong", children: parseInlineAst(match[0].slice(2, -2), links) });
    else if (match[0].startsWith("*")) out.push({ t: "em", children: parseInlineAst(match[0].slice(1, -1), links) });
    else if (match[0].startsWith("![")) {
      const target = linkTarget(match[2]);
      if (/^https?:\/\//i.test(target)) {
        out.push({ t: "ext_img", src: target, alt: match[1] });
      } else if (links && !/^(?!file:)[a-z][a-z0-9+.-]*:/i.test(target)) {
        // File URLs go through Orb's scoped file resolver, never webview navigation.
        out.push({
          t: "workspace_img",
          path: /%(?:2[35]|3a)/i.test(target) ? target : fileLinkTarget(target),
          alt: match[1] || target.split("/").pop() || target,
        });
      } else {
        out.push({ t: "text", text: match[0] });
      }
    } else if (match[0].startsWith("[")) out.push(...inlineTextAst(match[0], links));
    else if (match[0].startsWith("`")) out.push(...inlineTextAst(match[0], links));
    else out.push({ t: "math", text: match[3] ?? match[4] ?? match[5], display: match[4] !== undefined });
    last = match.index! + match[0].length;
  }
  if (last < text.length) out.push(...inlineTextAst(text.slice(last), links));
  return out;
}

function inlineTextAst(text: string, links = true): InlineNode[] {
  const out: InlineNode[] = [];
  const re =
    /(?<!\\)(?:\*\*(?=\S)(.+?)(?<=\S)\*\*|`([^`]+)`|\[((?:`[^`\n]*`|[^\]`\n])+)\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|(:codex-file-citation\{(?:[^"{}]|"(?:\\.|[^"\\])*")*\})|\*(?=\S)([^*\n]+)(?<=\S)\*)/g;
  let last = 0;
  for (let m = re.exec(text); m; m = re.exec(text)) {
    if (m.index > last) out.push(...plainInlineAst(text.slice(last, m.index), links));
    if (m[5] !== undefined) {
      const attributes = [...m[5].matchAll(/([a-z_]+)\s*=\s*("(?:\\.|[^"\\])*")/g)];
      const quoted = attributes.find((attribute) => attribute[1] === "path")?.[2];
      let path: string | undefined;
      try {
        path = quoted ? JSON.parse(quoted) : undefined;
      } catch {
        /* malformed citation remains readable */
      }
      if (path) out.push({ t: "file_ref", raw: path, label: path.split("/").pop() || path });
      else out.push({ t: "text", text: m[5] });
    } else if (m[6] !== undefined) out.push({ t: "em", children: parseInlineAst(m[6], links) });
    else if (m[1] !== undefined) out.push({ t: "strong", children: parseInlineAst(m[1], links) });
    else if (m[2] !== undefined) out.push({ t: "code", text: m[2], linkRef: links });
    else {
      const target = linkTarget(m[4]);
      const safe = safeHref(target);
      const children = parseInlineAst(m[3], false);
      // Keep escaped hashes and percent signs intact until the resolver splits the heading.
      if (!safe) out.push({ t: "file_link", raw: /%(?:2[35]|3a)/i.test(target) ? target : fileLinkTarget(target), children });
      else out.push({ t: "link", href: safe, children });
    }
    last = m.index + m[0].length;
  }
  if (last < text.length) out.push(...plainInlineAst(text.slice(last), links));
  return out;
}

export type Align = "left" | "center" | "right";
export type ListItem = { text: string; inl?: InlineNode[]; sub?: Block[] };
export type Block =
  | { t: "hr"; hydrated?: true }
  | { t: "math"; text: string; hydrated?: true }
  | { t: "h"; n: number; text: string; inl?: InlineNode[]; hydrated?: true }
  | { t: "p"; text: string; inl?: InlineNode[]; hydrated?: true }
  | { t: "ul"; items: (string | ListItem)[]; inl?: Array<InlineNode[] | undefined>; hydrated?: true }
  | { t: "ol"; items: (string | ListItem)[]; start: number; inl?: Array<InlineNode[] | undefined>; hydrated?: true }
  | { t: "pre"; lang: string; text: string; open?: true; hydrated?: true }
  | { t: "quote"; text: string; sub?: Block[]; hydrated?: true }
  | {
      t: "table";
      heads: string[];
      rows: string[][];
      aligns: Align[];
      headInl?: InlineNode[][];
      rowInl?: InlineNode[][][];
      hydrated?: true;
    };

function tableCells(line: string): string[] {
  const t = line.trim().replace(/^\|/, "").replace(/(?<!\\)\|$/, "");
  // GFM: `\|` is a pipe inside the cell, in code spans too.
  return t.split(/(?<!\\)\|/).map((c) => c.trim().replaceAll("\\|", "|"));
}
function sepAlign(cell: string): Align | null {
  const n = cell.replace(/\s/g, "").replace(/[−–—]/g, "-");
  if (!/^:?-+:?$/.test(n)) return null;
  const left = n.startsWith(":");
  const right = n.endsWith(":");
  if (left && right) return "center";
  if (right) return "right";
  return "left";
}
function isTableSep(line: string): boolean {
  const cells = tableCells(line);
  return cells.length > 0 && cells.every((c) => sepAlign(c) != null);
}
function isPipeRow(line: string): boolean {
  const t = line.trim();
  return t.startsWith("|") && tableCells(t).length >= 2;
}
function readTable(lines: string[], start: number): { block: Extract<Block, { t: "table" }>; next: number } | null {
  const header = lines[start];
  if (!isPipeRow(header) || start + 1 >= lines.length) return null;
  const sep = lines[start + 1];
  const hasSep = isTableSep(sep);
  if (!hasSep && !isPipeRow(sep)) return null;
  const heads = tableCells(header);
  const aligns = hasSep ? tableCells(sep).map((c) => sepAlign(c) ?? "left") : heads.map(() => "left" as Align);
  let i = start + (hasSep ? 2 : 1);
  const rows: string[][] = [];
  while (i < lines.length && isPipeRow(lines[i]) && !isTableSep(lines[i])) {
    rows.push(tableCells(lines[i++]));
  }
  if (!hasSep && rows.length === 0) return null;
  return { block: { t: "table", heads, rows, aligns }, next: i };
}

export function parseMarkdownRaw(src: string): Block[] {
  return parseBlocks(expandMediaLines(normalizeGluedFences(src.replace(/\r\n/g, "\n"))));
}

function isHrLine(line: string): boolean {
  const t = line.trim();
  return /^(?:-[ \t]*){3,}$|^(?:\*[ \t]*){3,}$|^(?:_[ \t]*){3,}$/.test(t);
}
function listMarker(line: string): { kind: "ul" | "ol"; indent: number; start?: number; rest: string } | null {
  if (isHrLine(line)) return null;
  const ul = /^( *)[-*+]\s+(.*)$/.exec(line);
  if (ul) return { kind: ul ? "ul" : "ol", indent: ul[1].length, rest: ul[2] };
  const ol = /^( *)(\d+)[.)]\s+(.*)$/.exec(line);
  if (ol) return { kind: "ol", indent: ol[1].length, start: Number(ol[2]), rest: ol[3] };
  return null;
}
function readList(
  lines: string[],
  startIdx: number,
  baseIndent: number,
  kind: "ul" | "ol",
): { block: Extract<Block, { t: "ul" | "ol" }>; next: number } {
  const items: (string | ListItem)[] = [];
  let i = startIdx;
  let startNum = 1;
  const firstMarker = listMarker(lines[i]);
  if (firstMarker?.start !== undefined) startNum = firstMarker.start;
  while (i < lines.length) {
    const m = listMarker(lines[i]);
    if (!m || m.kind !== kind || m.indent !== baseIndent) break;
    const headLines: string[] = [m.rest];
    const subLines: string[] = [];
    i++;
    while (i < lines.length) {
      const nextLine = lines[i];
      if (!nextLine.trim()) {
        let look = i + 1;
        while (look < lines.length && !lines[look].trim()) look++;
        if (look >= lines.length) break;
        const afterBlank = lines[look];
        const nextM = listMarker(afterBlank);
        if (nextM && nextM.indent === baseIndent && nextM.kind === kind) {
          i = look;
          break;
        }
        const lead = /^ */.exec(afterBlank)?.[0].length ?? 0;
        if (lead > baseIndent) {
          subLines.push("");
          i++;
          continue;
        }
        break;
      }
      const lead = /^ */.exec(nextLine)?.[0].length ?? 0;
      const fence = openingFence(nextLine);
      if (fence) {
        if (lead <= baseIndent) break;
        // Take the code block whole: a "# comment" or "---" in it is no heading or rule.
        do subLines.push(lines[i++]);
        while (i < lines.length && !closesFence(lines[i], fence));
        if (i < lines.length) subLines.push(lines[i++]);
        continue;
      }
      if (isHrLine(nextLine) || /^ {0,3}#{1,6}\s/.test(nextLine) || readTable(lines, i)) break;
      const nextM = listMarker(nextLine);
      if (nextM) {
        if (nextM.indent < baseIndent) break;
        if (nextM.indent === baseIndent) break;
        subLines.push(nextLine);
        i++;
        continue;
      }
      if (subLines.length > 0) {
        if (lead <= baseIndent && /^ {0,3}>/.test(nextLine)) break;
        subLines.push(nextLine);
        i++;
        continue;
      }
      if (/^ {0,3}>/.test(nextLine)) {
        if (lead > baseIndent) {
          subLines.push(nextLine);
          i++;
          continue;
        }
        break;
      }
      headLines.push(nextLine.trim());
      i++;
    }
    const text = headLines.join(" ");
    if (subLines.length > 0) {
      const nonEmptyIndents = subLines.filter((l) => l.trim()).map((l) => /^ */.exec(l)?.[0].length ?? 0);
      const strip = nonEmptyIndents.length ? Math.min(...nonEmptyIndents) : 0;
      const dedented = subLines.map((l) => (l.length >= strip ? l.slice(strip) : l.trimStart())).join("\n");
      const sub = parseBlocks(dedented);
      items.push(sub.length ? { text, sub } : text);
    } else {
      items.push(text);
    }
  }
  return {
    block: kind === "ol" ? { t: "ol", items, start: startNum } : { t: "ul", items },
    next: i,
  };
}
function parseBlocks(src: string): Block[] {
  const lines = normalizeLoosePipeTables(normalizeGluedFences(src.replace(/\r\n/g, "\n"))).split("\n");
  const out: Block[] = [];
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    const singleLineMath = /^\s*(?:\$\$(.+?)\$\$|\\\[(.+?)\\\])\s*$/.exec(line);
    if (singleLineMath) {
      out.push({ t: "math", text: singleLineMath[1] ?? singleLineMath[2] });
      i++;
      continue;
    }
    if (line.trim() === "$$" || line.trim() === "\\[") {
      const end = line.trim() === "$$" ? "$$" : "\\]";
      const start = i++;
      const content: string[] = [];
      while (i < lines.length && lines[i].trim() !== end) content.push(lines[i++]);
      if (i < lines.length) {
        i++;
        out.push({ t: "math", text: content.join("\n") });
      } else out.push({ t: "p", text: lines.slice(start).join("\n") });
      continue;
    }
    const fence = openingFence(line);
    if (fence) {
      const fenceIndent = /^ */.exec(line)?.[0].length ?? 0;
      const lang = fence.info;
      const buf: string[] = [];
      i++;
      while (i < lines.length && !closesFence(lines[i], fence)) {
        const raw = lines[i++];
        buf.push(fenceIndent > 0 && raw.startsWith(" ".repeat(fenceIndent)) ? raw.slice(fenceIndent) : raw);
      }
      const closed = i < lines.length;
      if (closed) i++;
      out.push(closed ? { t: "pre", lang, text: buf.join("\n") } : { t: "pre", lang, text: buf.join("\n"), open: true });
      continue;
    }
    if (isHrLine(line)) {
      out.push({ t: "hr" });
      i++;
      continue;
    }
    const hm = /^ {0,3}(#{1,6})\s+(.*)$/.exec(line);
    if (hm) {
      out.push({ t: "h", n: hm[1].length, text: hm[2] });
      i++;
      continue;
    }
    const marker = listMarker(line);
    if (marker) {
      const parsed = readList(lines, i, marker.indent, marker.kind);
      out.push(parsed.block);
      i = parsed.next;
      continue;
    }
    if (/^ {0,3}>/.test(line)) {
      const quoted: string[] = [];
      while (i < lines.length && /^ {0,3}>/.test(lines[i])) {
        quoted.push(lines[i++].replace(/^ {0,3}>[ \t]?/, ""));
      }
      out.push({ t: "quote", text: quoted.join("\n") });
      continue;
    }
    if (!line.trim()) {
      i++;
      continue;
    }
    const table = readTable(lines, i);
    if (table) {
      out.push(table.block);
      i = table.next;
      continue;
    }
    const buf = [line];
    i++;
    while (
      i < lines.length &&
      lines[i].trim() &&
      !isHrLine(lines[i]) &&
      !/^ {0,3}#{1,6}\s/.test(lines[i]) &&
      !listMarker(lines[i]) &&
      !/^\s*(?:\$\$|\\\[)/.test(lines[i]) &&
      !openingFence(lines[i]) &&
      !/^ {0,3}>/.test(lines[i]) &&
      !readTable(lines, i)
    ) {
      buf.push(lines[i++]);
    }
    out.push({ t: "p", text: buf.join(" ") });
  }
  return out;
}

/** Eagerly attach pre-parsed InlineNode[] + quote sub-blocks (for worker pre-computation)
 * and collect all closed code blocks and math formulas so Prism + KaTeX run in the same worker turn. */
export function hydrateMarkdownAst(blocks: Block[]): {
  codes: Array<{ text: string; lang: string }>;
  formulas: Array<{ text: string; display: boolean }>;
} {
  const codes: Array<{ text: string; lang: string }> = [];
  const formulas: Array<{ text: string; display: boolean }> = [];
  const seenCodes = new Set<string>();
  const seenFormulas = new Set<string>();

  const scanInline = (nodes: InlineNode[]) => {
    for (const n of nodes) {
      if (n.t === "math") {
        if (n.text.length < 4000) {
          const key = `${n.display ? "D" : "I"}${n.text}`;
          if (!seenFormulas.has(key)) {
            seenFormulas.add(key);
            formulas.push({ text: n.text, display: n.display });
          }
        }
      } else if (n.t === "strong" || n.t === "em" || n.t === "link" || n.t === "file_link") {
        scanInline(n.children);
      }
    }
  };

  const visit = (list: Block[]) => {
    for (const b of list) {
      b.hydrated = true;
      if (b.t === "math") {
        if (b.text.length < 4000) {
          const key = `D${b.text}`;
          if (!seenFormulas.has(key)) {
            seenFormulas.add(key);
            formulas.push({ text: b.text, display: true });
          }
        }
      } else if (b.t === "h" || b.t === "p") {
        b.inl ??= parseInlineAst(b.text);
        scanInline(b.inl);
      } else if (b.t === "ul" || b.t === "ol") {
        b.inl = b.items.map((it) => {
          if (typeof it === "string") {
            const parsed = parseInlineAst(it);
            scanInline(parsed);
            return parsed;
          }
          it.inl ??= parseInlineAst(it.text);
          scanInline(it.inl);
          if (it.sub) visit(it.sub);
          return undefined;
        });
      } else if (b.t === "pre") {
        if (!b.open && b.lang && !isMermaidLang(b.lang) && b.text && b.text.length <= 100_000) {
          const key = `${b.lang}\n${b.text}`;
          if (!seenCodes.has(key)) {
            seenCodes.add(key);
            codes.push({ text: b.text, lang: b.lang });
          }
        }
      } else if (b.t === "quote") {
        b.sub ??= parseMarkdownRaw(b.text);
        visit(b.sub);
      } else if (b.t === "table") {
        if (b.heads.some((h) => h !== "")) {
          b.headInl ??= b.heads.map((h) => {
            const parsed = parseInlineAst(h);
            scanInline(parsed);
            return parsed;
          });
        }
        b.rowInl ??= b.rows.map((row) =>
          row.map((c) => {
            const parsed = parseInlineAst(c);
            scanInline(parsed);
            return parsed;
          }),
        );
      }
    }
  };

  visit(blocks);
  return { codes, formulas };
}

/** Search the same block content without mounting historical Markdown. */
export function markdownText(source: string, parse: (src: string) => Block[] = parseMarkdownRaw): string {
  const plain = (text: string): string =>
    text
      .replace(new RegExp(RICH_TAG.source, "gi"), (tag, type: string, attrs: string, inner: string | undefined, off: number) =>
        parseRichTag(type, attrs, inner, richTagSpan(tag, type, attrs, off, text.length))?.label ?? tag,
      )
      .replace(
        /(?<!\\)(?:\*\*(?=\S)(.+?)(?<=\S)\*\*|`([^`]+)`|!\[([^\]]*)\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|\[((?:`[^`\n]*`|[^\]`\n])+)\]\((<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)|(:codex-file-citation\{(?:[^"{}]|"(?:\\.|[^"\\])*")*\})|\*(?=\S)([^*\n]+)(?<=\S)\*)/g,
        (match, bold, code, _alt, imgSrc, label, _href, citation, italic) => {
          if (citation !== undefined) {
            const quoted = [...citation.matchAll(/([a-z_]+)\s*=\s*("(?:\\.|[^"\\])*")/g)].find((a) => a[1] === "path")?.[2];
            try {
              const path = quoted ? JSON.parse(quoted) : undefined;
              if (path) return path.split("/").pop() || path;
            } catch {}
            return citation;
          }
          if (imgSrc !== undefined) {
            const target = linkTarget(imgSrc);
            return /^https?:\/\//i.test(target) || !/^(?!file:)[a-z][a-z0-9+.-]*:/i.test(target) ? "" : match;
          }
          if (bold !== undefined) return plain(bold);
          if (italic !== undefined) return plain(italic);
          if (code !== undefined) return code;
          return plain(label);
        },
      )
      .replace(/\\([\\`*_[\]{}()#+.!|>$-])/g, "$1");
  const blockText = (block: Block): string =>
    block.t === "hr"
      ? ""
      : block.t === "pre"
        ? isMermaidLang(block.lang) && !block.open
          ? ""
          : block.text
        : block.t === "quote"
          ? markdownText(block.text, parse)
          : block.t === "ul" || block.t === "ol"
            ? block.items
                .map((it) =>
                  typeof it === "string"
                    ? plain(it)
                    : [plain(it.text), ...(it.sub?.map(blockText) ?? [])].filter(Boolean).join("\n"),
                )
                .join("\n")
            : block.t === "table"
              ? [...(block.heads.some((h) => h !== "") ? [block.heads] : []), ...block.rows]
                  .flatMap((row) => row.map(plain))
                  .filter(Boolean)
                  .join("\n")
              : plain(block.text);
  return parse(source).map(blockText).filter(Boolean).join("\n");
}

function listItemEqual(a: string | ListItem, b: string | ListItem): boolean {
  if (typeof a === "string" || typeof b === "string") return a === b;
  if (a.text !== b.text) return false;
  const sa = a.sub,
    sb = b.sub;
  if (!sa && !sb) return true;
  if (!sa || !sb || sa.length !== sb.length) return false;
  for (let i = 0; i < sa.length; i++) if (!blockEqual(sa[i], sb[i])) return false;
  return true;
}

export function blockEqual(a: Block, b: Block): boolean {
  if (a === b) return true;
  if (a.t !== b.t) return false;
  switch (a.t) {
    case "hr":
      return true;
    case "math":
    case "p":
    case "quote":
      return a.text === (b as typeof a).text;
    case "h":
      return a.n === (b as typeof a).n && a.text === (b as typeof a).text;
    case "pre":
      return a.lang === (b as typeof a).lang && a.open === (b as typeof a).open && a.text === (b as typeof a).text;
    case "ul":
    case "ol": {
      const bo = b as typeof a;
      if (a.t === "ol" && a.start !== (bo as Extract<Block, { t: "ol" }>).start) return false;
      if (a.items.length !== bo.items.length) return false;
      for (let i = 0; i < a.items.length; i++) if (!listItemEqual(a.items[i], bo.items[i])) return false;
      return true;
    }
    case "table": {
      const bt = b as typeof a;
      if (a.heads.length !== bt.heads.length || a.rows.length !== bt.rows.length || a.aligns.length !== bt.aligns.length) return false;
      for (let i = 0; i < a.heads.length; i++) if (a.heads[i] !== bt.heads[i]) return false;
      for (let i = 0; i < a.aligns.length; i++) if (a.aligns[i] !== bt.aligns[i]) return false;
      for (let r = 0; r < a.rows.length; r++) {
        if (a.rows[r].length !== bt.rows[r].length) return false;
        for (let c = 0; c < a.rows[r].length; c++) if (a.rows[r][c] !== bt.rows[r][c]) return false;
      }
      return true;
    }
  }
}

/** The same block again keeps its object, so the list keeps its DOM. */
function reuseBlocks(previous: Block[], next: Block[]): Block[] {
  return next.map((block, index) => {
    const old = previous[index];
    return old && blockEqual(old, block) ? old : block;
  });
}

function utf8LenSlice(s: string, start: number, end: number): number {
  let bytes = 0;
  for (let i = start; i < end; i++) {
    const c = s.charCodeAt(i);
    if (c < 0x80) bytes += 1;
    else if (c < 0x800) bytes += 2;
    else if (c >= 0xd800 && c <= 0xdbff && i + 1 < end && (s.charCodeAt(i + 1) & 0xfc00) === 0xdc00) {
      bytes += 4;
      i++;
    } else bytes += 3;
  }
  return bytes;
}

export const STREAM_MAX_OPEN_TAIL_BYTES = 16_384;

export type StreamTailCommitState = {
  totalBytes: number;
  committedBytes: number;
  checkpointBytes: number;
};

const EMPTY_STREAM_TAIL: Uint8Array<ArrayBufferLike> = new Uint8Array(0);

export function stepMarkdownTailCommit(
  state: StreamTailCommitState,
  chunkBytes: number,
  rawCommitBytes: number,
  maxOpenTailBytes = STREAM_MAX_OPEN_TAIL_BYTES,
  inTailOrByteLen: Uint8Array | number = EMPTY_STREAM_TAIL,
): StreamTailCommitState & { admitted: boolean; checkpointForced: boolean } {
  if (
    !Number.isInteger(chunkBytes) ||
    chunkBytes < 0 ||
    !Number.isInteger(rawCommitBytes) ||
    !Number.isInteger(maxOpenTailBytes) ||
    !Number.isInteger(state.totalBytes) ||
    !Number.isInteger(state.committedBytes) ||
    !Number.isInteger(state.checkpointBytes) ||
    (typeof inTailOrByteLen === "number" && (!Number.isInteger(inTailOrByteLen) || inTailOrByteLen < 0))
  ) {
    return { ...state, admitted: false, checkpointForced: false };
  }
  const newLen = state.totalBytes + chunkBytes;
  const tailByteLen = typeof inTailOrByteLen === "number" ? inTailOrByteLen : inTailOrByteLen.byteLength;
  const scratchInBytes = typeof inTailOrByteLen === "number" ? 0 : Math.min(tailByteLen, STREAM_MAX_OPEN_TAIL_BYTES);
  const scratch = orbKernelScratchSliceStep(scratchInBytes);
  if (typeof inTailOrByteLen !== "number" && scratch.inView.byteLength > 0) {
    scratch.inView.set(inTailOrByteLen.subarray(0, scratch.inView.byteLength));
  }
  const sliceRes = orbWireStreamSliceStep({
    inTail: typeof inTailOrByteLen !== "number" && scratch.inView.byteLength > 0 ? scratch.inView : EMPTY_STREAM_TAIL,
    outBuf: scratch.outView,
    inPtr: tailByteLen === 0 ? 0 : scratch.inOffset,
    outPtr: scratch.outOffset,
    inTailBytesLen: tailByteLen,
    prevLen: state.totalBytes,
    prevCommit: state.committedBytes,
    prevCheckpoint: state.checkpointBytes,
    newLen,
    rawCommit: rawCommitBytes,
    maxOpenTailBytes,
  });
  if (sliceRes.status !== 0 || !sliceRes.verdict || !sliceRes.verdict.admitted) {
    return { ...state, admitted: false, checkpointForced: false };
  }
  const nextCommitted = Math.max(state.committedBytes, Math.min(newLen, rawCommitBytes));
  return {
    totalBytes: newLen,
    committedBytes: nextCommitted,
    checkpointBytes: sliceRes.verdict.nextCheckpoint,
    admitted: true,
    checkpointForced: sliceRes.verdict.checkpointForced,
  };
}

export type IncrementalMarkdownParser = ((text: string) => Block[]) & {
  readonly scannedBytes: number;
  readonly parsedBytes: number;
};

export function createIncrementalMarkdown(parse: (src: string) => Block[] = parseMarkdownRaw): IncrementalMarkdownParser {
  let previous = "",
    boundary = 0,
    scanCursor = 0;
  let fence: CodeFence | null = null,
    math = false,
    inList = false,
    listBaseIndent = 0,
    listAfterBlank = false,
    listKind: "ul" | "ol" = "ul",
    inQuote = false;
  let fenceStart = -1,
    fenceBodyStart = 0,
    fenceIndent = 0,
    fenceIndentPad = "",
    fenceLang = "";
  let fencePrefixBlocks: Block[] | null = null,
    fenceAccText = "",
    fenceBodyCursor = 0,
    fenceHasLines = false,
    fenceCleanRaw = false;
  let stable: Block[] = [],
    unstable: Block[] = [];
  let scannedBytes = 0,
    parsedBytes = 0;
  let commitState: StreamTailCommitState = { totalBytes: 0, committedBytes: 0, checkpointBytes: 0 };
  let lastUtf8Cursor = 0;
  let checkpointCursor = 0,
    checkpointUtf8Offset = 0,
    checkpointParaPrefix = "";
  let checkpointPrefixBlocks: Block[] | null = null;

  const samePrefix = (next: string): boolean => {
    const plen = previous.length;
    if (plen === 0) return true;
    return next.length >= plen && next.startsWith(previous);
  };

  const dedentLine = (raw: string): string => {
    const clean = raw.endsWith("\r") ? raw.slice(0, -1) : raw;
    return fenceIndent > 0 && clean.startsWith(fenceIndentPad) ? clean.slice(fenceIndent) : clean;
  };

  const resetFenceState = () => {
    fenceStart = -1;
    fencePrefixBlocks = null;
    fenceAccText = "";
    fenceBodyCursor = 0;
    fenceHasLines = false;
    fenceCleanRaw = false;
  };

  const resetCheckpointState = (nextBoundary: number, nextCommittedUtf8: number) => {
    checkpointCursor = nextBoundary;
    checkpointUtf8Offset = nextCommittedUtf8;
    checkpointParaPrefix = "";
    checkpointPrefixBlocks = null;
  };

  const fn = ((text: string): Block[] => {
    if (!samePrefix(text)) {
      boundary = 0;
      scanCursor = 0;
      fence = null;
      math = false;
      inList = false;
      listBaseIndent = 0;
      listAfterBlank = false;
      inQuote = false;
      resetFenceState();
      resetCheckpointState(0, 0);
      stable = [];
      unstable = [];
      commitState = { totalBytes: 0, committedBytes: 0, checkpointBytes: 0 };
      lastUtf8Cursor = 0;
    }
    previous = text;

    let newCommitBoundary = boundary;
    while (true) {
      const nl = text.indexOf("\n", scanCursor);
      if (nl === -1) break;
      const rawLine = text.slice(scanCursor, nl);
      const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
      const lineStart = scanCursor;
      scanCursor = nl + 1;
      scannedBytes += utf8LenSlice(text, lineStart, nl) + 1;

      if (!fence && !math && /^ {0,3}>/.test(line)) {
        const qLead = /^ */.exec(line)?.[0].length ?? 0;
        if (!(inList && qLead > listBaseIndent)) {
          inQuote = true;
          inList = false;
          listAfterBlank = false;
          continue;
        }
      }
      if (!fence && !math && inQuote) {
        if (!line.trim()) {
          newCommitBoundary = scanCursor;
        }
        inQuote = false;
      }

      if (fence) {
        if (closesFence(line, fence)) {
          fence = null;
          resetFenceState();
        }
        continue;
      }
      if (!math) fence = openingFence(line);
      if (fence) {
        const fLead = /^ */.exec(line)?.[0].length ?? 0;
        if (inList && listAfterBlank && fLead <= listBaseIndent) {
          inList = false;
          listAfterBlank = false;
        }
        if (!inList) {
          fenceStart = lineStart;
          fenceBodyStart = scanCursor;
          fenceBodyCursor = scanCursor;
          fenceIndent = fLead;
          fenceIndentPad = fenceIndent > 0 ? " ".repeat(fenceIndent) : "";
          fenceLang = fence.info;
          fencePrefixBlocks = null;
          fenceAccText = "";
          fenceHasLines = false;
          fenceCleanRaw = fenceIndent === 0;
        } else {
          resetFenceState();
        }
        continue;
      }
      if (!math) {
        const glued = splitGluedFence(line);
        if (glued) {
          inList = false;
          listAfterBlank = false;
          fence = { char: 96, length: 3, info: glued.lang };
          fenceStart = lineStart + glued.offset;
          fenceBodyStart = scanCursor;
          fenceBodyCursor = scanCursor;
          fenceIndent = 0;
          fenceIndentPad = "";
          fenceLang = glued.lang;
          fencePrefixBlocks = null;
          fenceAccText = "";
          fenceHasLines = false;
          fenceCleanRaw = true;
          continue;
        }
      }
      if (["$$", "\\[", "\\]"].includes(line.trim())) math = !math;
      if (!math) {
        const lm = listMarker(line);
        if (lm) {
          if (!inList) {
            inList = true;
            listBaseIndent = lm.indent;
            listKind = lm.kind;
            listAfterBlank = false;
          } else if (listAfterBlank) {
            if (lm.indent > listBaseIndent || (lm.indent === listBaseIndent && lm.kind === listKind)) {
              listAfterBlank = false;
            } else {
              inList = true;
              listBaseIndent = lm.indent;
              listKind = lm.kind;
              listAfterBlank = false;
            }
          } else if (lm.indent < listBaseIndent || (lm.indent === listBaseIndent && lm.kind !== listKind)) {
            listBaseIndent = lm.indent;
            listKind = lm.kind;
          }
        } else if (!line.trim()) {
          if (!inList) newCommitBoundary = scanCursor;
          else listAfterBlank = true;
        } else {
          const lead = /^ */.exec(line)?.[0].length ?? 0;
          if (inList && listAfterBlank) {
            if (lead > listBaseIndent) listAfterBlank = false;
            else {
              inList = false;
              listAfterBlank = false;
            }
          } else if (inList && (isHrLine(line) || /^ {0,3}#{1,6}\s/.test(line))) {
            inList = false;
            listAfterBlank = false;
          }
        }
      }
    }

    const deltaUtf8 = text.length > lastUtf8Cursor ? utf8LenSlice(text, lastUtf8Cursor, text.length) : 0;
    lastUtf8Cursor = text.length;
    let newlyCommittedBytes = commitState.committedBytes;
    if (newCommitBoundary > boundary) {
      const newlyCommitted = text.slice(boundary, newCommitBoundary);
      const commitDelta = utf8LenSlice(text, boundary, newCommitBoundary);
      parsedBytes += commitDelta;
      newlyCommittedBytes += commitDelta;
      stable = [...stable, ...parse(newlyCommitted)];
      boundary = newCommitBoundary;
      unstable = [];
      resetCheckpointState(boundary, newlyCommittedBytes);
    }
    const totalUtf8Now = commitState.totalBytes + deltaUtf8;
    const openTailBytesLen = Math.max(
      0,
      totalUtf8Now -
        (fence && fenceStart >= boundary
          ? Math.max(newlyCommittedBytes, totalUtf8Now - STREAM_MAX_OPEN_TAIL_BYTES)
          : Math.max(newlyCommittedBytes, checkpointUtf8Offset)),
    );
    const steppedCommit = stepMarkdownTailCommit(
      commitState,
      deltaUtf8,
      newlyCommittedBytes,
      STREAM_MAX_OPEN_TAIL_BYTES,
      openTailBytesLen,
    );
    if (steppedCommit.admitted) {
      commitState = {
        totalBytes: steppedCommit.totalBytes,
        committedBytes: steppedCommit.committedBytes,
        checkpointBytes: steppedCommit.checkpointBytes,
      };
    }

    if (fence && fenceStart >= boundary) {
      const trailingRaw = text.slice(scanCursor);
      const trailingClean = trailingRaw.endsWith("\r") ? trailingRaw.slice(0, -1) : trailingRaw;
      if (!closesFence(trailingClean, fence)) {
        if (fencePrefixBlocks === null) {
          const prefixSlice = text.slice(boundary, fenceStart);
          parsedBytes += utf8LenSlice(text, boundary, fenceStart);
          fencePrefixBlocks = prefixSlice ? reuseBlocks(unstable, parse(prefixSlice)) : [];
        }
        if (fenceCleanRaw) {
          if (text.indexOf("\r", fenceBodyCursor) !== -1) {
            fenceCleanRaw = false;
            if (fenceHasLines) fenceAccText = text.slice(fenceBodyStart, fenceBodyCursor - 1);
          } else {
            const lastNl = text.lastIndexOf("\n");
            if (lastNl >= fenceBodyCursor) {
              parsedBytes += utf8LenSlice(text, fenceBodyCursor, lastNl + 1);
              fenceBodyCursor = lastNl + 1;
              fenceHasLines = true;
            }
            if (fenceBodyCursor < text.length) parsedBytes += utf8LenSlice(text, fenceBodyCursor, text.length);
            const openText = text.slice(fenceBodyStart);
            const openBlock: Block = { t: "pre", lang: fenceLang, text: openText, open: true };
            const prevOpen = unstable[fencePrefixBlocks.length];
            if (prevOpen && prevOpen.t === "pre" && prevOpen.lang === fenceLang && prevOpen.open === true && prevOpen.text === openText) {
              return [...stable, ...unstable];
            }
            unstable = [...fencePrefixBlocks, openBlock];
            return [...stable, ...unstable];
          }
        }
        while (true) {
          const nl = text.indexOf("\n", fenceBodyCursor);
          if (nl === -1) break;
          const rawLine = text.slice(fenceBodyCursor, nl);
          parsedBytes += utf8LenSlice(text, fenceBodyCursor, nl) + 1;
          fenceBodyCursor = nl + 1;
          const dedented = dedentLine(rawLine);
          fenceAccText = fenceHasLines ? `${fenceAccText}\n${dedented}` : dedented;
          fenceHasLines = true;
        }
        let openText: string;
        if (fenceBodyCursor === text.length && fenceBodyCursor > fenceBodyStart) {
          openText = `${fenceAccText}\n`;
        } else if (fenceBodyCursor < text.length) {
          parsedBytes += utf8LenSlice(text, fenceBodyCursor, text.length);
          const dedentedTrail = dedentLine(trailingRaw);
          openText = fenceHasLines ? `${fenceAccText}\n${dedentedTrail}` : dedentedTrail;
        } else {
          openText = "";
        }
        const openBlock: Block = { t: "pre", lang: fenceLang, text: openText, open: true };
        const prevOpen = unstable[fencePrefixBlocks.length];
        if (prevOpen && prevOpen.t === "pre" && prevOpen.lang === fenceLang && prevOpen.open === true && prevOpen.text === openText) {
          return [...stable, ...unstable];
        }
        unstable = [...fencePrefixBlocks, openBlock];
        return [...stable, ...unstable];
      }
    }

    if (!fence && !math && !inList && !inQuote && steppedCommit.checkpointForced) {
      let advanced = false;
      const flushParaPrefix = () => {
        if (!checkpointParaPrefix) return;
        if (checkpointPrefixBlocks === null) {
          const prefixSlice = text.slice(boundary, checkpointCursor);
          parsedBytes += utf8LenSlice(text, boundary, checkpointCursor);
          checkpointPrefixBlocks = prefixSlice ? reuseBlocks(unstable, parse(prefixSlice)) : [];
        }
        checkpointPrefixBlocks = [...checkpointPrefixBlocks, { t: "p", text: checkpointParaPrefix }];
        checkpointParaPrefix = "";
      };
      const ensurePrefixBlocks = () => {
        if (checkpointPrefixBlocks !== null) return;
        const prefixSlice = text.slice(boundary, checkpointCursor);
        parsedBytes += utf8LenSlice(text, boundary, checkpointCursor);
        checkpointPrefixBlocks = prefixSlice ? reuseBlocks(unstable, parse(prefixSlice)) : [];
      };
      while (checkpointUtf8Offset < commitState.checkpointBytes) {
        const nl = text.indexOf("\n", checkpointCursor);
        if (nl === -1 || nl >= scanCursor) break;
        const rawLine = text.slice(checkpointCursor, nl);
        const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
        const expandedLine = mediaLineTag(line) ?? line;
        const lineUtf8 = utf8LenSlice(text, checkpointCursor, nl) + 1;
        if (!expandedLine.trim()) {
          flushParaPrefix();
          ensurePrefixBlocks();
          parsedBytes += lineUtf8;
          checkpointCursor = nl + 1;
          checkpointUtf8Offset += lineUtf8;
          advanced = true;
          continue;
        }
        const singleLineSelfDelimited =
          isHrLine(expandedLine) ||
          /^ {0,3}#{1,6}\s/.test(expandedLine) ||
          /^\s*(?:\$\$(.+?)\$\$|\\\[(.+?)\\\])\s*$/.test(expandedLine);
        if (singleLineSelfDelimited) {
          flushParaPrefix();
          ensurePrefixBlocks();
          parsedBytes += lineUtf8;
          checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(expandedLine)];
          checkpointCursor = nl + 1;
          checkpointUtf8Offset += lineUtf8;
          advanced = true;
          continue;
        }
        const opened = anyOpeningFence(expandedLine);
        if (opened) {
          let closeStart = nl + 1;
          let closeEnd = -1;
          while (closeStart < scanCursor) {
            const cnl = text.indexOf("\n", closeStart);
            if (cnl === -1 || cnl >= scanCursor) break;
            const cline = text.slice(closeStart, cnl).replace(/\r$/, "");
            if (closesFence(cline, opened)) {
              closeEnd = cnl + 1;
              break;
            }
            closeStart = cnl + 1;
          }
          if (closeEnd !== -1) {
            flushParaPrefix();
            ensurePrefixBlocks();
            const spanUtf8 = utf8LenSlice(text, checkpointCursor, closeEnd);
            parsedBytes += spanUtf8;
            checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(text.slice(checkpointCursor, closeEnd - 1))];
            checkpointCursor = closeEnd;
            checkpointUtf8Offset += spanUtf8;
            advanced = true;
            continue;
          }
          flushParaPrefix();
          break;
        }
        if (expandedLine.trim() === "$$" || expandedLine.trim() === "\\[") {
          const endTok = expandedLine.trim() === "$$" ? "$$" : "\\]";
          let closeStart = nl + 1;
          let closeEnd = -1;
          while (closeStart < scanCursor) {
            const cnl = text.indexOf("\n", closeStart);
            if (cnl === -1 || cnl >= scanCursor) break;
            if (text.slice(closeStart, cnl).replace(/\r$/, "").trim() === endTok) {
              closeEnd = cnl + 1;
              break;
            }
            closeStart = cnl + 1;
          }
          if (closeEnd !== -1) {
            flushParaPrefix();
            ensurePrefixBlocks();
            const spanUtf8 = utf8LenSlice(text, checkpointCursor, closeEnd);
            parsedBytes += spanUtf8;
            checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(text.slice(checkpointCursor, closeEnd - 1))];
            checkpointCursor = closeEnd;
            checkpointUtf8Offset += spanUtf8;
            advanced = true;
            continue;
          }
          flushParaPrefix();
          break;
        }
        if (/^ {0,3}>/.test(expandedLine)) {
          let qPos = nl + 1;
          let ended = false;
          while (qPos < scanCursor) {
            const qnl = text.indexOf("\n", qPos);
            if (qnl === -1 || qnl >= scanCursor) break;
            const qline = text.slice(qPos, qnl).replace(/\r$/, "");
            if (!/^ {0,3}>/.test(qline)) {
              ended = true;
              break;
            }
            qPos = qnl + 1;
          }
          if (ended) {
            flushParaPrefix();
            ensurePrefixBlocks();
            const spanUtf8 = utf8LenSlice(text, checkpointCursor, qPos);
            parsedBytes += spanUtf8;
            checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(text.slice(checkpointCursor, qPos - 1))];
            checkpointCursor = qPos;
            checkpointUtf8Offset += spanUtf8;
            advanced = true;
            continue;
          }
          flushParaPrefix();
          break;
        }
        const nextNl = text.indexOf("\n", nl + 1);
        const nextLine = text.slice(nl + 1, nextNl === -1 ? text.length : nextNl).replace(/\r$/, "");
        if (expandedLine.includes("|") || nextLine.includes("|")) {
          if (nextNl !== -1 && nextNl < scanCursor && (expandedLine.includes("|") || isTableSep(nextLine))) {
            let tPos = nl + 1;
            let ended = false;
            while (tPos < scanCursor) {
              const tnl = text.indexOf("\n", tPos);
              if (tnl === -1 || tnl >= scanCursor) break;
              const tline = text.slice(tPos, tnl).replace(/\r$/, "");
              if (!tline.includes("|") && !isTableSep(tline)) {
                ended = true;
                break;
              }
              tPos = tnl + 1;
            }
            if (ended) {
              flushParaPrefix();
              ensurePrefixBlocks();
              const spanUtf8 = utf8LenSlice(text, checkpointCursor, tPos);
              parsedBytes += spanUtf8;
              checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(text.slice(checkpointCursor, tPos - 1))];
              checkpointCursor = tPos;
              checkpointUtf8Offset += spanUtf8;
              advanced = true;
              continue;
            }
          }
          flushParaPrefix();
          break;
        }
        if (listMarker(expandedLine) !== null) {
          const lm = listMarker(expandedLine)!;
          let lPos = nl + 1;
          let ended = false;
          while (lPos < scanCursor) {
            const lnl = text.indexOf("\n", lPos);
            if (lnl === -1 || lnl >= scanCursor) break;
            const lline = text.slice(lPos, lnl).replace(/\r$/, "");
            if (!lline.trim()) {
              let lookPos = lnl + 1;
              let nextNonEmptyStart = -1;
              let nextNonEmptyEnd = -1;
              while (lookPos < scanCursor) {
                const knl = text.indexOf("\n", lookPos);
                if (knl === -1 || knl >= scanCursor) break;
                if (text.slice(lookPos, knl).trim()) {
                  nextNonEmptyStart = lookPos;
                  nextNonEmptyEnd = knl;
                  break;
                }
                lookPos = knl + 1;
              }
              if (nextNonEmptyStart === -1) break;
              const afterBlank = text.slice(nextNonEmptyStart, nextNonEmptyEnd).replace(/\r$/, "");
              const nextM = listMarker(afterBlank);
              const lead = /^ */.exec(afterBlank)?.[0].length ?? 0;
              if ((nextM && nextM.indent === lm.indent && nextM.kind === lm.kind) || lead > lm.indent) {
                lPos = nextNonEmptyEnd + 1;
                continue;
              }
              ended = true;
              lPos = nextNonEmptyStart;
              break;
            }
            const lead = /^ */.exec(lline)?.[0].length ?? 0;
            const opened = openingFence(lline);
            if (opened) {
              if (lead <= lm.indent) {
                ended = true;
                break;
              }
              let close = lnl + 1;
              let closed = false;
              while (!closed) {
                const cnl = text.indexOf("\n", close);
                if (cnl === -1 || cnl >= scanCursor) break;
                closed = closesFence(text.slice(close, cnl), opened);
                close = cnl + 1;
              }
              if (!closed) break;
              lPos = close;
              continue;
            }
            if (isHrLine(lline) || /^ {0,3}#{1,6}\s/.test(lline)) {
              ended = true;
              break;
            }
            const nextM = listMarker(lline);
            if (nextM && (nextM.indent < lm.indent || (nextM.indent === lm.indent && nextM.kind !== lm.kind))) {
              ended = true;
              break;
            }
            if (lead <= lm.indent && /^ {0,3}>/.test(lline)) {
              ended = true;
              break;
            }
            lPos = lnl + 1;
          }
          if (ended) {
            flushParaPrefix();
            ensurePrefixBlocks();
            const spanUtf8 = utf8LenSlice(text, checkpointCursor, lPos);
            parsedBytes += spanUtf8;
            checkpointPrefixBlocks = [...checkpointPrefixBlocks!, ...parse(text.slice(checkpointCursor, lPos - 1))];
            checkpointCursor = lPos;
            checkpointUtf8Offset += spanUtf8;
            advanced = true;
            continue;
          }
          flushParaPrefix();
          break;
        }
        if (/^\s*(?:\$\$|\\\[)/.test(expandedLine)) {
          flushParaPrefix();
          break;
        }
        ensurePrefixBlocks();
        parsedBytes += lineUtf8;
        checkpointParaPrefix = checkpointParaPrefix ? `${checkpointParaPrefix} ${expandedLine}` : expandedLine;
        checkpointCursor = nl + 1;
        checkpointUtf8Offset += lineUtf8;
        advanced = true;
      }
      if ((checkpointParaPrefix || checkpointCursor > boundary) && (checkpointPrefixBlocks !== null || checkpointCursor > boundary)) {
        if (checkpointPrefixBlocks === null) {
          const prefixSlice = text.slice(boundary, checkpointCursor);
          parsedBytes += utf8LenSlice(text, boundary, checkpointCursor);
          checkpointPrefixBlocks = reuseBlocks(unstable, parse(prefixSlice));
        }
        const remSlice = text.slice(checkpointCursor);
        parsedBytes += utf8LenSlice(text, checkpointCursor, text.length);
        const remBlocks = remSlice ? parse(remSlice) : [];
        let mergedTail: Block[];
        if (checkpointParaPrefix) {
          if (remBlocks.length > 0 && remBlocks[0].t === "p") {
            mergedTail = [
              { t: "p", text: `${checkpointParaPrefix} ${remBlocks[0].text}` },
              ...remBlocks.slice(1),
            ];
          } else {
            mergedTail = [{ t: "p", text: checkpointParaPrefix }, ...remBlocks];
          }
        } else {
          mergedTail = remBlocks;
        }
        if (!advanced && unstable.length === checkpointPrefixBlocks.length + mergedTail.length) {
          const firstAfter = unstable[checkpointPrefixBlocks.length];
          if (mergedTail.length === 1 && firstAfter?.t === "p" && firstAfter.text === (mergedTail[0] as Extract<Block, { t: "p" }>).text) {
            return [...stable, ...unstable];
          }
        }
        unstable = reuseBlocks(unstable, [...checkpointPrefixBlocks, ...mergedTail]);
        return [...stable, ...unstable];
      }
    } else if ((fence || math || inList || inQuote) && (checkpointParaPrefix || checkpointPrefixBlocks !== null)) {
      resetCheckpointState(boundary, commitState.committedBytes);
    }

    const tailSlice = text.slice(boundary);
    parsedBytes += utf8LenSlice(text, boundary, text.length);
    unstable = reuseBlocks(unstable, parse(tailSlice));
    return [...stable, ...unstable];
  }) as IncrementalMarkdownParser;

  Object.defineProperties(fn, {
    scannedBytes: { get: () => scannedBytes },
    parsedBytes: { get: () => parsedBytes },
  });
  return fn;
}
