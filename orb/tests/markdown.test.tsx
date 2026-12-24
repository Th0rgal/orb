import { createSignal } from "solid-js";
import { beforeAll, describe, expect, it } from "vitest";
import { render } from "@solidjs/testing-library";
import { parseMarkdown, MdView, loadKatex, markdownText } from "../src/Markdown";
import { parseInlineAst } from "../src/markdownAst";
import { RICH_TAG } from "../src/richTags";
beforeAll(() => loadKatex());
import { MATH_REPLY } from "./markdown-math.fixture";

const HEX_ZEROS = `On this DGX Spark the generator runs at about **1.29 billion addresses/s** (mean of three 20 s GB10 runs: 1299 / 1287 / 1281 M addr/s).

This tool's \`--until-score S\` counts **leading zero bytes** (\`0x00…\`), not hex characters. **S bytes = 2S hex zeros.** Expected wait is geometric: \`16^n / 1.29e9\` seconds for **n hex zeros**, or \`256^S / 1.29e9\` for **S zero bytes**. Median is ~0.69× that; ~95% of runs finish by ~3×.

| Hex zeros \`n\` | Address looks like | Byte score \`S\` | Expected keys | Expected time | 95% time |
|---:|---|---:|---:|---|---|
| 4 | \`0x0000…\` | 2 | 6.6×10⁴ | **50 µs** | 0.2 ms |
| 6 | \`0x000000…\` | 3 | 1.7×10⁷ | **13 ms** | 40 ms |
| 8 | \`0x00000000…\` | 4 | 4.3×10⁹ | **3.3 s** | 10 s |
| 10 | \`0x0000000000…\` | 5 | 1.1×10¹² | **14 min** | 42 min |
| 12 | \`0x000000000000…\` | 6 | 2.8×10¹⁴ | **2.5 days** | 7.6 days |
| 14 | \`0x00000000000000…\` | 7 | 7.2×10¹⁶ | **1.8 years** | 5.3 years |
| 16 | \`0x0000000000000000…\` | 8 | 1.8×10¹⁹ | **450 years** | 1.4 millennia |
| 20 | 10 zero bytes | 10 | 1.2×10²⁴ | **3×10⁷ years** | — |

That matches what we already saw: score 3 (\`0x000000…\`) in the first kernel, score 4 (\`0x00000000…\`) in a few seconds.
`;

describe("parseMarkdown", () => {
  it("keeps GFM tables as tables instead of one mashed paragraph", () => {
    const src = [
      "## GB10 results",
      "| Item | Result |",
      "|---|---|",
      "| Device | NVIDIA GB10 |",
      "| Throughput | **1.29B** addr/s |",
      "",
      "After the table.",
    ].join("\n");
    const blocks = parseMarkdown(src);
    expect(blocks).toMatchObject([
      { t: "h", n: 2, text: "GB10 results" },
      { t: "table", heads: ["Item", "Result"], rows: [["Device", "NVIDIA GB10"], ["Throughput", "**1.29B** addr/s"]] },
      { t: "p", text: "After the table." },
    ]);
  });

  it("parses GFM alignment separators and inline code in headers", () => {
    const src = [
      "Median is ~0.69× that; ~95% of runs finish by ~3×.",
      "",
      "| Hex zeros `n` | Address looks like | Byte score `S` | Expected keys | Expected time | 95% time |",
      "|---:|---|---:|---:|---|---|",
      "| 4 | `0x0000…` | 2 | 6.6×10⁴ | **50 µs** | 0.2 ms |",
      "| 6 | `0x000000…` | 3 | 1.7×10⁷ | **13 ms** | 40 ms |",
      "",
      "That matches what we already saw.",
    ].join("\n");
    const blocks = parseMarkdown(src);
    expect(blocks.map((b) => b.t)).toEqual(["p", "table", "p"]);
    expect(blocks[1]).toMatchObject({
      t: "table",
      heads: ["Hex zeros `n`", "Address looks like", "Byte score `S`", "Expected keys", "Expected time", "95% time"],
      aligns: ["right", "left", "right", "right", "left", "left"],
    });
    expect((blocks[1] as { rows: string[][] }).rows).toHaveLength(2);
  });

  it("keeps an escaped pipe inside its table cell", () => {
    const src = [
      "| Flag | Values |",
      "|---|---|",
      "| `--mode` | `fast \\| safe` |",
      "| `--level` | low \\| high |",
      "| ends with | a \\|",
    ].join("\n");
    expect(parseMarkdown(src)).toMatchObject([
      {
        t: "table",
        heads: ["Flag", "Values"],
        rows: [["`--mode`", "`fast | safe`"], ["`--level`", "low | high"], ["ends with", "a |"]],
      },
    ]);
    const { container } = render(() => <MdView text={src} />);
    expect([...container.querySelectorAll("tbody td:last-child")].map((td) => td.textContent)).toEqual([
      "fast | safe",
      "low | high",
      "a |",
    ]);
  });

  it("shows an image whose target has spaces, parentheses, angle brackets or a title", () => {
    expect(parseInlineAst("![shot](/tmp/Screenshot (1).png)")).toEqual([
      { t: "workspace_img", path: "/tmp/Screenshot (1).png", alt: "shot" },
    ]);
    expect(parseInlineAst("![](</tmp/My Shots/a b.png>)")).toEqual([
      { t: "workspace_img", path: "/tmp/My Shots/a b.png", alt: "a b.png" },
    ]);
    expect(parseInlineAst('![chart](out/chart.png "Last week")')).toEqual([
      { t: "workspace_img", path: "out/chart.png", alt: "chart" },
    ]);
    expect(parseInlineAst("![logo](https://example.com/Logo_(2).png).")).toEqual([
      { t: "ext_img", src: "https://example.com/Logo_(2).png", alt: "logo" },
      { t: "ref_text", text: "." },
    ]);
    expect(markdownText('See ![chart](out/my chart.png "Last week") here')).toBe("See  here");
  });

  it("leaves the title out of a link's target", () => {
    const { container } = render(() => (
      <MdView text={`[docs](https://example.com/a "The docs"), [site](<https://example.com/b>)`} />
    ));
    expect([...container.querySelectorAll("a")].map((a) => a.getAttribute("href"))).toEqual([
      "https://example.com/a",
      "https://example.com/b",
    ]);
    expect(parseInlineAst("[notes](docs/notes.md 'Notes')")).toMatchObject([{ t: "file_link", raw: "docs/notes.md" }]);
  });

  it("keeps asterisks with spaces around them as text", () => {
    const src = "5 * 3 * 2 = 30, 2 ** 3 ** 2, and *this* is **bold**.";
    const { container } = render(() => <MdView text={src} />);
    expect(container.textContent).toBe("5 * 3 * 2 = 30, 2 ** 3 ** 2, and this is bold.");
    expect(container.querySelector("em")?.textContent).toBe("this");
    expect(container.querySelector("strong")?.textContent).toBe("bold");
    expect(markdownText(src)).toBe("5 * 3 * 2 = 30, 2 ** 3 ** 2, and this is bold.");
  });

  it("reads `1)` lines as a numbered list", () => {
    expect(parseMarkdown("Two options:\n1) keep it\n2) drop it")).toMatchObject([
      { t: "p", text: "Two options:" },
      { t: "ol", start: 1, items: ["keep it", "drop it"] },
    ]);
  });

  it("renders the vanity Hex zeros estimate as an HTML table", () => {
    const blocks = parseMarkdown(HEX_ZEROS);
    expect(blocks.some((b) => b.t === "table")).toBe(true);
    const { container } = render(() => <MdView text={HEX_ZEROS} compact />);
    expect(container.querySelectorAll("table")).toHaveLength(1);
    expect(container.querySelectorAll("th").length).toBe(6);
    expect(container.querySelectorAll("tr").length).toBe(9); // header + 8 data
    expect(container.textContent).not.toContain("|---|");
  });
});

it("keeps quote separators and paragraphs in one blockquote",()=>{
 const text="> Salut **équipe**.\n>\n> Le rapport est prêt.\n>\n> Merci.";
 const {container}=render(()=><MdView text={text}/>);
 expect(container.querySelectorAll('blockquote')).toHaveLength(1);
 expect(container.querySelectorAll('blockquote p')).toHaveLength(3);
 expect(container.textContent).not.toContain('>');
 expect(container.querySelector('blockquote strong')?.textContent).toBe('équipe');
});
it("renders nested quotes, lists and fenced code within a quote",()=>{
 const {container}=render(()=><MdView text={'> Outer\n>\n> > Inner\n>\n> - one\n> - two\n>\n> ```txt\n> code\n> ```\n\nOutside'}/>);
 expect(container.querySelectorAll('blockquote')).toHaveLength(2);
 expect(container.querySelectorAll('blockquote li')).toHaveLength(2);
 expect(container.querySelector('blockquote pre')?.textContent).toBe('code');
 expect(container.querySelector(':scope > .md > p')?.textContent).toBe('Outside');
});

it("links bare URLs without swallowing surrounding punctuation", () => {
 const {container}=render(()=><MdView text={'**Verity** : https://github.com/lfglabs-dev/verity/pull/2438, puis (https://example.com/page). https://example.com/a_(b).'}/>);
 expect(Array.from(container.querySelectorAll('a')).map(a=>a.getAttribute('href'))).toEqual(['https://github.com/lfglabs-dev/verity/pull/2438','https://example.com/page','https://example.com/a_(b)']);
 expect(container.textContent).toContain('2438, puis (https://example.com/page).');
});
it("does not autolink code or nest anchors inside Markdown links", () => {
 const {container}=render(()=><MdView text={'`https://example.com/code` [https://example.com/label](https://example.com/target)\n\n```\nhttps://example.com/fenced\n```'}/>);
 expect(container.querySelectorAll('a')).toHaveLength(1);
 expect(container.querySelector('a')?.getAttribute('href')).toBe('https://example.com/target');
 expect(container.querySelector('a a')).toBeNull();
});

import { fireEvent, waitFor } from "@solidjs/testing-library";
import { vi } from "vitest";
import { FileReferenceContext } from "../src/fileReferenceContext";

it("renders code-formatted file link labels and opens only the destination", async () => {
  const path = '/Users/thomas/.orb/project-context/server/account/verity-core/files/Context/Verity.md';
  const ref = {source: 'workspace', path, name: 'Verity.md'};
  const open = vi.fn(), resolve = vi.fn(async () => [ref]);
  const {container, getByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open, search: () => {}}}>
    <MdView text={`- [\`Context/Verity.md\`](file://${path}): Covers Verity.`}/>
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getByRole('button', {name: 'Context/Verity.md'})).toBeTruthy());
  expect(container.textContent).toBe('Context/Verity.md: Covers Verity.');
  expect(container.querySelector('.file-reference code')?.textContent).toBe('Context/Verity.md');
  expect(container.querySelectorAll('.file-reference')).toHaveLength(1);
  expect(container.querySelector('button')).toBeNull();
  expect(resolve).toHaveBeenCalledExactlyOnceWith(path);
  fireEvent.click(getByRole('button', {name: 'Context/Verity.md'}));
  expect(open).toHaveBeenCalledWith([ref]);
});

it("does not resolve a plain file label inside an already resolved link", async () => {
  const path = 'audit/IMPLEMENTATION-BRIEF.md';
  const ref = {source: 'workspace', path, name: 'IMPLEMENTATION-BRIEF.md'};
  const resolve = vi.fn(async () => [ref]);
  const {container, getByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open: () => {}, search: () => {}}}>
    <MdView text={'[IMPLEMENTATION-BRIEF.md](audit/IMPLEMENTATION-BRIEF.md)'}/>
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getByRole('button', {name: 'IMPLEMENTATION-BRIEF.md'})).toBeTruthy());
  expect(container.querySelectorAll('.file-reference')).toHaveLength(1);
  expect(resolve).toHaveBeenCalledExactlyOnceWith(path);
});

it("resolves Windows file URLs without the URL-only leading slash", async () => {
  const path = 'C:/Users/Jane/project/readme.md';
  const ref = {source: 'workspace', path, name: 'readme.md'};
  const resolve = vi.fn(async () => [ref]);
  const {getByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open: () => {}, search: () => {}}}>
    <MdView text={'[`readme.md`](file:///C:/Users/Jane/project/readme.md)'}/>
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getByRole('button', {name: 'readme.md'})).toBeTruthy());
  expect(resolve).toHaveBeenCalledExactlyOnceWith(path);
});

it("keeps brackets inside code-formatted file link labels", async () => {
  const path = '/tmp/array.ts';
  const ref = {source: 'workspace', path, name: 'array.ts'};
  const resolve = vi.fn(async () => [ref]);
  const {container, getByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open: () => {}, search: () => {}}}>
    <MdView text={'[`array[i].ts`](file:///tmp/array.ts)'}/>
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getByRole('button', {name: 'array[i].ts'})).toBeTruthy());
  expect(container.querySelector('.file-reference code')?.textContent).toBe('array[i].ts');
  expect(container.textContent).toBe('array[i].ts');
  expect(resolve).toHaveBeenCalledExactlyOnceWith(path);
});

it("handles balanced parentheses and angle-bracketed destinations in file links", async () => {
  const path = '/tmp/My (draft).pdf';
  const ref = {source: 'workspace', path, name: 'My (draft).pdf'};
  const resolve = vi.fn(async () => [ref]);
  const {container, getAllByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open: () => {}, search: () => {}}}>
    <MdView text={'**[details (`safe`)](file:///tmp/My (draft).pdf)** and [`other`](<file:///tmp/My (draft).pdf>)'}/>
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getAllByRole('button')).toHaveLength(2));
  expect(container.textContent).toBe('details (safe) and other');
  expect(resolve).toHaveBeenCalledWith(path);
});

it("renders formatted link labels even without a file resolver", () => {
  const {container} = render(() => <MdView text={'[\`files/Context/\`](file:///tmp/Context/) [**notes**](file:///tmp/notes.md) [\`docs\`](https://example.com/docs)'}/>);
  expect(container.textContent).toBe('files/Context/ notes docs');
  expect(container.querySelectorAll('code')).toHaveLength(2);
  expect(container.querySelector('strong')?.textContent).toBe('notes');
  expect(container.querySelector('a code')?.textContent).toBe('docs');
});

it("decodes local file URLs while keeping unsupported URLs out of the resolver", async () => {
  const ref = {source: 'workspace', path: '/tmp/My notes.md', name: 'My notes.md'};
  const resolve = vi.fn(async () => [ref]);
  const {getByRole, container} = render(() => <FileReferenceContext.Provider value={{resolve, open: () => {}, search: () => {}}}>
    <MdView text={'[`notes`](file://localhost/tmp/My%20notes.md#L12) [`remote`](file://other-host/tmp/notes.md) [`unsafe`](javascript:alert)'} />
  </FileReferenceContext.Provider>);
  await waitFor(() => expect(getByRole('button', {name: 'notes'})).toBeTruthy());
  expect(resolve).toHaveBeenCalledExactlyOnceWith('/tmp/My notes.md#L12');
  expect(container.querySelectorAll('.file-reference')).toHaveLength(1);
  expect(container.querySelector('a')).toBeNull();
});

it("keeps inline file references selectable without remounting child text nodes or navigating on drag-select", async () => {
  let finish!: (refs: Array<{source: string; path: string; name: string}>) => void;
  const resolve = vi.fn(() => new Promise<Array<{source: string; path: string; name: string}>>((r) => { finish = r; }));
  const open = vi.fn();
  const {container, getByRole} = render(() => <FileReferenceContext.Provider value={{resolve, open, search: () => {}}}>
    <MdView text={'Inspect `orb/src/Transcript.tsx` carefully.'} />
  </FileReferenceContext.Provider>);
  const codeBefore = container.querySelector('code')!;
  expect(codeBefore.textContent).toBe('orb/src/Transcript.tsx');
  finish([{source: 'workspace', path: 'orb/src/Transcript.tsx', name: 'Transcript.tsx'}]);
  const refEl = await waitFor(() => getByRole('button', {name: 'orb/src/Transcript.tsx'}));
  expect(refEl.tagName).toBe('SPAN');
  expect(container.querySelector('code')).toBe(codeBefore);
  const range = document.createRange();
  range.selectNodeContents(codeBefore);
  const sel = window.getSelection()!;
  sel.removeAllRanges();
  sel.addRange(range);
  fireEvent.click(refEl);
  expect(open).not.toHaveBeenCalled();
  sel.removeAllRanges();
  fireEvent.click(refEl);
  expect(open).toHaveBeenCalledTimes(1);
});

it("keeps a complete Markdown file link inside a code span literal", () => {
  const text = '`[notes](file:///tmp/notes.md)`';
  const {container} = render(() => <MdView text={text}/>);
  expect(container.querySelector('code')?.textContent).toBe('[notes](file:///tmp/notes.md)');
  expect(container.querySelector('a, button')).toBeNull();
});

it("renders Codex output citations through the file resolver and opens the original path", async () => {
  const path='/Users/thomas/.orb/local-workspaces/default/output/pdf/index-32.pdf';
  const ref={source:'workspace',path,name:'index-32.pdf'};
  const open=vi.fn(), resolve=vi.fn(async()=>[ref]);
  const {getByRole,container}=render(()=><FileReferenceContext.Provider value={{resolve,open,search:()=>{}}}><MdView text={`Download :codex-file-citation{purpose="output" path="${path}"} here.`}/></FileReferenceContext.Provider>);
  await waitFor(()=>expect(getByRole('button',{name:'index-32.pdf'})).toBeTruthy());
  expect(resolve).toHaveBeenCalledWith(path);
  fireEvent.click(getByRole('button',{name:'index-32.pdf'}));
  expect(open).toHaveBeenCalledWith([ref]);
  expect(container.textContent).toBe('Download index-32.pdf here.');
});

it("keeps citation examples inside code literal and handles spaces and markdown punctuation in paths",()=>{
  const citation=':codex-file-citation{path="/tmp/My [draft] (2).pdf" purpose="output"}';
  const {container}=render(()=><MdView text={`${citation}\n\n\`${citation}\`\n\n\`\`\`text\n${citation}\n\`\`\``}/>);
  expect(container.querySelector('p')?.textContent).toBe('My [draft] (2).pdf');
  expect(container.querySelector('p code')?.textContent).toBe(citation);
  expect(container.querySelector('pre')?.textContent).toContain(citation);
});

describe("emphasis around code spans", () => {
  it("keeps asterisks in link destinations opaque to surrounding emphasis", () => {
    const {container} = render(() => <MdView text={'*[docs](https://example.com/search?q=*)* *[file](file:///tmp/a*b.md)* **[`docs`](https://example.com/search?q=**)**'}/>);
    expect([...container.querySelectorAll('em')].map(node => node.textContent)).toEqual(['docs', 'file']);
    expect(container.querySelector('strong')?.textContent).toBe('docs');
    expect([...container.querySelectorAll('a')].map(node => node.getAttribute('href'))).toEqual(['https://example.com/search?q=*', 'https://example.com/search?q=**']);
    expect(container.textContent).toBe('docs file docs');
  });
  it("preserves emphasis around links with plain and code-formatted labels", () => {
    const {container} = render(() => <MdView text={'**[docs](https://example.com)** *[notes](file:///tmp/notes.md)* **[`code docs`](https://example.com/code)** *[`code notes`](file:///tmp/notes.md)*'}/>);
    expect([...container.querySelectorAll('strong')].map(node => node.textContent)).toEqual(['docs', 'code docs']);
    expect([...container.querySelectorAll('em')].map(node => node.textContent)).toEqual(['notes', 'code notes']);
    expect(container.querySelectorAll('strong a')).toHaveLength(2);
    expect(container.querySelector('strong a code')?.textContent).toBe('code docs');
    expect(container.querySelector('em code')?.textContent).toBe('code notes');
    expect(container.textContent).toBe('docs notes code docs code notes');
  });
  it("renders bold that ends with a code span", () => {
    const { container } = render(() => <MdView text={"- **La mission `be655506`** continue de travailler sur `final/*`.\n- **La PR #1 est mergée dans `main`** avec un commit (`12c18b46`)."} />);
    const strong = [...container.querySelectorAll("strong")].map(node => node.textContent);
    expect(strong).toEqual(["La mission be655506", "La PR #1 est mergée dans main"]);
    expect(container.querySelector("strong code")?.textContent).toBe("be655506");
    expect(container.textContent).not.toContain("**");
    expect(container.querySelectorAll("code")).toHaveLength(4);
  });
  it("renders bold that starts with or surrounds a code span", () => {
    const { container } = render(() => <MdView text={"**`main`** is protected and **use `a` then `b` here** works."} />);
    expect([...container.querySelectorAll("strong")].map(node => node.textContent)).toEqual(["main", "use a then b here"]);
    expect(container.textContent).not.toContain("**");
  });
  it("keeps asterisks inside code and separate bold runs apart", () => {
    const { container } = render(() => <MdView text={"**a** uses `x ** y` and **b**; escaped \\*\\*not `bold`\\*\\*"} />);
    expect([...container.querySelectorAll("strong")].map(node => node.textContent)).toEqual(["a", "b"]);
    expect([...container.querySelectorAll("code")].map(node => node.textContent)).toEqual(["x ** y", "bold"]);
    expect(container.textContent).toContain("**not bold**");
  });
});

import { incrementalMarkdown } from "../src/Markdown";
it("streaming keeps the identity of blocks that did not change", () => {
  const parse = incrementalMarkdown();
  const first = parse("# Title\n\nParagraph one\n\n```lean\ntheorem a");
  const second = parse("# Title\n\nParagraph one\n\n```lean\ntheorem a := by\n  simp");
  expect(second.length).toBe(first.length);
  // Stable blocks (before the last blank line) and the unchanged tail blocks are the same objects.
  expect(second[0]).toBe(first[0]);
  expect(second[1]).toBe(first[1]);
  expect(second[2]).not.toBe(first[2]);
  const third = parse("# Title\n\nParagraph one\n\n```lean\ntheorem a := by\n  simp\n```\n\nDone");
  expect(third[0]).toBe(first[0]);
  expect(third.at(-1)).toMatchObject({ t: "p" });
});

it("checkpointed streaming over a giant unclosed fence scans O(N) bytes and matches parseMarkdown", () => {
  const parse = incrementalMarkdown();
  let full = "# Stream report\n\nIntro paragraph.\n\n```rust\n";
  parse(full);
  for (let i = 0; i < 256; i++) {
    const line = `  let row_${i} = compute(a | b | c, ${i}); // ~~~ not a closing fence\n`;
    full += line.padEnd(1023, " ") + "\n";
    const blocks = parse(full);
    expect(blocks.at(-1)).toMatchObject({ t: "pre", lang: "rust", open: true });
  }
  const totalUtf8 = new TextEncoder().encode(full).length;
  expect(parse.scannedBytes).toBe(totalUtf8);
  expect(parse.parsedBytes).toBeLessThanOrEqual(totalUtf8 * 2);
  expect(parse(full)).toEqual(parseMarkdown(full));
  full += "```\n\nSummary a | b | c\n1 | 2 | 3\n4 | 5 | 6\n";
  expect(parse(full)).toEqual(parseMarkdown(full));
});

it("checkpointed streaming over a giant unclosed paragraph (>16 KiB without blank lines) bounds re-parse work and matches parseMarkdown", () => {
  const parse = incrementalMarkdown();
  let full = "# Preamble\n\n";
  parse(full);
  for (let i = 0; i < 64; i++) {
    full += `Line ${i}: ` + "plain prose token ".repeat(30) + "\n";
    parse(full);
  }
  const totalUtf8 = new TextEncoder().encode(full).length;
  expect(totalUtf8).toBeGreaterThan(32_768);
  expect(parse.scannedBytes).toBe(totalUtf8);
  expect(parse.parsedBytes).toBeLessThan(totalUtf8 * 25);
  expect(parse(full)).toEqual(parseMarkdown(full));
  full += "\nClosing paragraph.\n";
  expect(parse(full)).toEqual(parseMarkdown(full));
});

it("checkpointed streaming folds headings, MEDIA: directives, rich tags, fences, quotes, tables, and lists in O(N) without blank lines and ignores RICH_TAG.lastIndex", () => {
  const parse = incrementalMarkdown();
  let full = "# Unblanked Section\nMEDIA:/tmp/chart.png\nLead with <file path=\"./spec.pdf\" name=\"Spec\" />\n> quoted note\n```ts\nconst ok = 1;\n```\n| Col A | Col B |\n| --- | --- |\n| 1 | 2 |\n- item one\n- item two\n### Subsection\n";
  parse(full);
  for (let i = 0; i < 64; i++) {
    RICH_TAG.lastIndex = 9999;
    full += `Continuation ${i}: ` + "alpha beta gamma ".repeat(32) + "\n";
    parse(full);
  }
  const totalUtf8 = new TextEncoder().encode(full).length;
  expect(totalUtf8).toBeGreaterThan(32_768);
  expect(parse.scannedBytes).toBe(totalUtf8);
  expect(parse.parsedBytes).toBeLessThan(totalUtf8 * 25);
  expect(parse(full)).toEqual(parseMarkdown(full));

  RICH_TAG.lastIndex = 9999;
  const tagMsg = 'First <image path="./one.png" alt="One" /> and <file path="./two.pdf">Two</file>.';
  expect(markdownText(tagMsg)).toBe("First One and Two.");
  RICH_TAG.lastIndex = 9999;
  const { container } = render(() => <MdView text={tagMsg} />);
  expect(container.textContent).toContain("Two");
});

it("detects mid-document interior edits >4096 chars, preserves list-nested open fences after blank lines, and scans long GFM preambles linearly", () => {
  const parse = incrementalMarkdown();
  const paras = Array.from({ length: 50 }, (_, i) => `Paragraph ${String(i).padStart(2, "0")}: ` + "x".repeat(84));
  const doc1 = paras.join("\n\n");
  expect(doc1.length).toBeGreaterThan(4096);
  expect(parse(doc1)).toEqual(parseMarkdown(doc1));
  const doc2 = doc1.slice(0, 301) + "Y" + doc1.slice(302) + "\n\nTail";
  expect(parse(doc2)).toEqual(parseMarkdown(doc2));

  const parseListFence = incrementalMarkdown();
  const openNested = "- item\n\n  ```js\n  const x = 1;\n";
  expect(parseListFence(openNested)).toEqual(parseMarkdown(openNested));
  const closedNested = openNested + "  ```\n";
  expect(parseListFence(closedNested)).toEqual(parseMarkdown(closedNested));

  const longGfm = Array.from({ length: 10000 }, () => "plain text without pipes").join("\n") + "\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n";
  const t0 = performance.now();
  const parsed = parseMarkdown(longGfm);
  const dt = performance.now() - t0;
  expect(parsed.at(-1)).toMatchObject({ t: "table" });
  expect(dt).toBeLessThan(200);
});

it("renders nested indented bullet and numbered lists instead of collapsing dashed lines onto one line", () => {
  const src = [
    "### 2.2 Assumptions That Mask a Code / Logic Edge Case",
    "1. **Assumption `A7` in `APR-1`**:",
    "   - **What it masks**: `setApr` and `setAprs` do not check `!isEpochRunning`.",
    "   - **Client view**: Agreed that APR should stay fixed during a fixed-rate epoch.",
    "   - **Recommendation**: Guard `setApr` and `setAprs`.",
    "2. **Checkpoint Coherence `A-P1`**:",
    "   - **What it masks**: `depositDuringEpoch` mints shares.",
    "   - **PoC for William**:",
    "     - `test_CE_4_forcedAccounting`: lowers `priceAA` by 1-wei rounding.",
    "     - `test_CE_4_materialDrop`: lowers `priceAA` by > 1 bp.",
    "",
    "---",
    "",
    "After divider.",
  ].join("\n");
  const { container } = render(() => <MdView text={src} />);
  const topItems = container.querySelectorAll(":scope > .md > ol > li");
  expect(topItems).toHaveLength(2);
  expect(topItems[0].querySelectorAll(":scope > ul > li")).toHaveLength(3);
  expect(topItems[1].querySelectorAll(":scope > ul > li")).toHaveLength(2);
  expect(topItems[1].querySelectorAll(":scope > ul > li ul > li")).toHaveLength(2);
  expect(container.querySelector("hr")).not.toBeNull();
});


describe("LaTeX in mission replies", () => {
  it("renders numeric formulas and display math embedded in a list", () => {
    const text = MATH_REPLY;
    const {container} = render(() => <MdView text={text}/>);
    expect(container.querySelectorAll(".katex")).toHaveLength(4);
    expect(container.querySelectorAll(".md-math-block .katex-display")).toHaveLength(1);
    expect(container.querySelector("strong .katex")).not.toBeNull();
    expect(container.querySelector(".katex-error")).toBeNull();
    expect([...container.querySelectorAll("annotation")].map(node => node.textContent)).toEqual([
      String.raw`2^{64} - 9\,999 \le \text{amount} + \text{fee} \le 2^{64} - 1\,617`,
      String.raw`2^{64} \approx 1.84 \times 10^{19}`, String.raw`8\,383`, String.raw`2 \times 10^{15}`,
    ]);
  });

  it("preserves prices, escaped dollars and code alongside numeric and symbolic math", () => {
    const text = [
      "Prices: $15 and $20. Escaped: \\$5. Code: `$2^{64}$`. Math: $123$, $x + 1$, and \\(2^8\\).",
      "", "```text", "$$2^{64}$$", "```",
    ].join("\n");
    const {container} = render(() => <MdView text={text}/>);
    expect(container.querySelectorAll(".katex")).toHaveLength(3);
    expect(container.textContent).toContain("Prices: $15 and $20. Escaped: $5.");
    expect(container.querySelector("p code")?.textContent).toBe("$2^{64}$");
    expect(container.querySelector("pre")?.textContent).toBe("$$2^{64}$$");
    expect(container.querySelector(".katex-error")).toBeNull();
  });
});

it("keeps a /btw selection across bold and plain text while later blocks stream", () => {
  const paragraph = "Target **8–16 concurrent tasks**, where resources permit, with a suffix long enough to wrap across lines in a narrow side panel.";
  const [text, update] = createSignal(paragraph + "\n\nExamples:");
  const {container} = render(() => <MdView compact searchable text={text()} />);
  const p = container.querySelector("p")!;
  const selection = window.getSelection()!;
  const range = document.createRange();
  range.selectNodeContents(p);
  selection.removeAllRanges();
  selection.addRange(range);
  const expected = paragraph.replaceAll("**", "");
  expect(selection.toString()).toBe(expected);
  update(text() + "\n\n- One\n- Two");
  expect(container.querySelectorAll("li")).toHaveLength(2);
  expect(selection.toString()).toBe(expected);
  selection.removeAllRanges();
});
