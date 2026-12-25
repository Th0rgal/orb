import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { cleanup, render, screen, waitFor } from "@solidjs/testing-library";
import DOMPurify from "dompurify";
import { MdView, parseMarkdown } from "../src/Markdown";
import { mermaidRasterDensity } from "../src/MermaidBlock";
import { safeCss, stripDirectives, cachedMermaid, clearMermaidCache, hashSource, mermaidCacheSize, renderMermaid, sanitizeSvg, setMermaidLoader, quoteEdgeLabels, textMeasurer } from "../src/mermaidRenderer";

// Exercise the compatibility path without a browser layout engine.
vi.mock("pele/lazy", () => ({ renderAsync: vi.fn().mockRejectedValue(new Error("unsupported")) }));

const theme = { primaryColor: "#123456" };
let parse: ReturnType<typeof vi.fn>, renderFn: ReturnType<typeof vi.fn>;
beforeEach(() => {
  clearMermaidCache();
  parse = vi.fn(async (src: string) => { if (src.includes("broken")) throw new Error("Parse error on line 2:\nExpecting 'NODE_STRING', got 'EOF'"); return true; });
  renderFn = vi.fn(async (id: string, src: string) => ({ svg: `<svg id="${id}" viewBox="0 0 120 40"><text>${src.length}</text><script>alert(1)</script></svg>` }));
  setMermaidLoader(async () => ({ mermaid: { initialize: vi.fn(), parse, render: renderFn } as any, purify: DOMPurify }));
});
afterEach(() => { cleanup(); setMermaidLoader(undefined); });

it("marks unterminated fences as still streaming", () => {
  expect(parseMarkdown("```mermaid\nflowchart LR\n  A-->B")).toEqual([{ t: "pre", lang: "mermaid", text: "flowchart LR\n  A-->B", open: true }]);
  expect(parseMarkdown("```mermaid\nflowchart LR\n```")).toEqual([{ t: "pre", lang: "mermaid", text: "flowchart LR" }]);
});

it("repairs a syntax error before falling back if the browser rejects the Pele image", async () => {
  const { renderAsync } = await import("pele/lazy");
  const pele = vi.mocked(renderAsync);
  pele.mockRejectedValueOnce(Object.assign(new Error("Label"), { code: "syntax" }))
      .mockResolvedValueOnce({ svg: '<svg viewBox="0 0 42 17"><text>Label</text></svg>' } as Awaited<ReturnType<typeof renderAsync>>);
  const decode = vi.fn().mockRejectedValue(new Error("Invalid image"));
  vi.stubGlobal("Image", class { decode = decode; });
  try {
    const result = await renderMermaid("graph TD\nA -->|SOLVED (ok)| B", theme);
    expect(pele).toHaveBeenLastCalledWith('graph TD\nA -->|"SOLVED (ok)"| B', expect.anything());
    expect(decode).toHaveBeenCalledOnce();
    expect(result.ok && result.width).toBe(120);
    expect(renderFn).toHaveBeenCalledOnce();
  } finally { vi.unstubAllGlobals(); }
});

it("measures each label once per font without asking whether fonts are loaded", () => {
  const measured: string[] = [];
  const context = { font: "", measureText(text: string) { measured.push(`${this.font}|${text}`); return { width: text.length }; } };
  const getContext = vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(context as any);
  const check = vi.fn(() => false);
  const fonts = Object.getOwnPropertyDescriptor(document, "fonts");
  Object.defineProperty(document, "fonts", { configurable: true, value: { size: 0, check } });
  try {
    const measurer = textMeasurer("Sans")!;
    for (let i = 0; i < 3; i++) for (const style of [0, 1, 2, 4, 8, 16]) expect(measurer.width("label", 12, style)).toBe(5);
    expect(measured).toEqual(["12px Sans|label", "bold 12px Sans|label", "italic 12px Sans|label", "12px monospace|label", "10px Sans|label"]);
    expect(check).not.toHaveBeenCalled();
    getContext.mockReturnValue(null);
    expect(textMeasurer("Sans")).toBeUndefined();
  } finally {
    getContext.mockRestore();
    if (fonts) Object.defineProperty(document, "fonts", fonts); else delete (document as any).fonts;
  }
});

it("does not retry a Pele resource limit through Mermaid", async () => {
  const { renderAsync } = await import("pele/lazy");
  vi.mocked(renderAsync).mockRejectedValueOnce(Object.assign(new Error("Too many edges"), { code: "limit" }));
  expect(await renderMermaid("graph TD\nA-->B", theme)).toEqual({ ok: false, error: "Too many edges" });
  expect(parse).not.toHaveBeenCalled();
});

it("returns the parser message for invalid source without rendering", async () => {
  const result = await renderMermaid("flowchart LR\n  broken -->", theme);
  expect(result).toEqual({ ok: false, error: expect.stringContaining("Parse error on line 2") });
  expect(renderFn).not.toHaveBeenCalled();
});

it("shares the fixed Mermaid fallback across queued and later pane widths", async () => {
  const src = "graph TD\nA-->B";
  const [a, b] = await Promise.all([renderMermaid(src, theme, 240), renderMermaid(src, theme, 400)]);
  expect(a).toBe(b);
  expect(cachedMermaid(src, theme, 560)).toBe(a);
  expect(renderFn).toHaveBeenCalledTimes(1);
  expect(mermaidCacheSize()).toBe(1);
});

it("caches by source and theme and shares concurrent renders", async () => {
  const [a, b] = await Promise.all([renderMermaid("graph TD\nA-->B", theme), renderMermaid("graph TD\nA-->B", theme)]);
  expect(a).toBe(b);
  expect(renderFn).toHaveBeenCalledTimes(1);
  expect(cachedMermaid("graph TD\nA-->B", theme)).toBe(a);
  await renderMermaid("graph TD\nA-->B", theme);
  expect(renderFn).toHaveBeenCalledTimes(1);
  await renderMermaid("graph TD\nA-->B", { primaryColor: "#ffffff" });
  expect(renderFn).toHaveBeenCalledTimes(2);
  expect(mermaidCacheSize()).toBe(2);
  expect(a.ok && a.width).toBe(120);
  expect(a.ok && a.svg).not.toContain("<script");
  expect(hashSource("ab")).not.toBe(hashSource("ba"));
});

it("strips scripts, handlers and links from rendered SVG", () => {
  const out = sanitizeSvg(DOMPurify, '<svg><g onclick="x()"><a href="javascript:alert(1)"><text>t</text></a></g><foreignObject><div xmlns="http://www.w3.org/1999/xhtml"><span>label</span><img src=x onerror=alert(1)></div></foreignObject><script>1</script></svg>');
  expect(out).not.toMatch(/onclick|onerror|javascript:|<script|href/);
  expect(out).toContain("label");
});

it("serialises sanitised SVG as XML so it decodes as an image", () => {
  const out = sanitizeSvg(DOMPurify, '<svg width="100%" viewBox="0 0 10 10"><foreignObject><div xmlns="http://www.w3.org/1999/xhtml"><p>Théorème&nbsp;racine<br>ligne 2</p></div></foreignObject></svg>');
  expect(out).toMatch(/^<svg[^>]*xmlns="http:\/\/www.w3.org\/2000\/svg"/);
  expect(out).toContain('width="10"');
  expect(out).toContain('height="10"');
  expect(out).toMatch(/<br\s*\/>/);
  expect(new DOMParser().parseFromString(out, "image/svg+xml").querySelector("parsererror")).toBeNull();
});

it("quotes flowchart edge labels with brackets only for flowcharts", () => {
  expect(quoteEdgeLabels("flowchart LR\n  A -->|SOLVED (ok) ou REJECTED| B\n  B -->|plain| C")).toBe('flowchart LR\n  A -->|"SOLVED (ok) ou REJECTED"| B\n  B -->|plain| C');
  expect(quoteEdgeLabels('flowchart LR\n  A -->|"already (quoted)"| B')).toBe('flowchart LR\n  A -->|"already (quoted)"| B');
  expect(quoteEdgeLabels("sequenceDiagram\n  A->>B: x|(y)|")).toBe("sequenceDiagram\n  A->>B: x|(y)|");
});

it("falls back to the source with a note when a diagram is invalid", async () => {
  render(() => <MdView text={"```mermaid\nflowchart LR\n  broken -->\n```\n\nafter"} />);
  await waitFor(() => expect(screen.getByRole("note").textContent).toContain("Couldn't render diagram"), { timeout: 2000 });
  expect(screen.getByRole("note").textContent).toContain("Parse error on line 2");
  expect(screen.getByText(/broken -->/)).toBeTruthy();
  expect(screen.getByText("after")).toBeTruthy();
});

it("does not render while the fence is open", async () => {
  render(() => <MdView text={"```mermaid\nflowchart LR\n  A-->B"} />);
  await new Promise((r) => setTimeout(r, 300));
  expect(parse).not.toHaveBeenCalled();
  expect(screen.getByRole("button", { name: "Diagram" }).hasAttribute("disabled")).toBe(true);
});

it("neutralises directives, external CSS and links", async () => {
  expect(stripDirectives('%%{init: {"themeCSS": "x"}}%%\nflowchart LR\nA-->B')).toBe("\nflowchart LR\nA-->B");
  expect(safeCss(".m{marker-end:url(#arrow)} @keyframes dash { to { stroke-dashoffset: 0 } }")).toBe(true);
  for (const bad of ['@import "https://e.x/a.css";', ".n{background:url(https://e.x/p.png)}", ".n{background:u\\72l(https://e.x/p.png)}", ".n{background:\\75rl(x)}",
    ".n{background-image:image-set('https://e.x/p.png' 1x)}", "@font-face{font-family:x;src:local(a)}", "@media all{.a{fill:red}}", ".n{fill:url( 'https://e.x' )}"]) expect(safeCss(bad), bad).toBe(false);
  const out = sanitizeSvg(DOMPurify, '<svg><style>@import url(https://e.x/a.css); .a{fill:url("https://e.x/t")}</style><rect style="fill:u\\rl(https://e.x/q)" filter="url(https://e.x/f)" marker-end="url(#m)"/><a xlink:href="https://e.x"><text>t</text></a><set attributeName="href" to="https://e.x"/><animate attributeName="fill"/><animateTransform/></svg>');
  expect(out).not.toMatch(/<set|<animate/i);
  expect(out).not.toMatch(/e\.x|@import|href/);
  expect(out).toContain('marker-end="url(#m)"');
  await renderMermaid('%%{init: {"theme":"dark"}}%%\ngraph TD\nA-->B', theme);
  expect(parse).toHaveBeenCalledWith("\ngraph TD\nA-->B");
});

it("caps mermaid viewer bitmap density inside GPU texture bounds while keeping zoomed text crisp", () => {
  expect(mermaidRasterDensity(800, 600, 1, 2)).toBe(4);
  expect(mermaidRasterDensity(800, 600, 3, 2)).toBeCloseTo(4096 / 800, 4);
  const wide = mermaidRasterDensity(5000, 400, 2, 2);
  expect(5000 * wide).toBeLessThanOrEqual(4096.01);
});

it("opens expanded diagram at <= 100% without upscaling and handles pinch-zoom, Ctrl shortcuts and bounds clamping", async () => {
  render(() => <MdView text={"```mermaid\nflowchart LR\n  A-->B\n```"} />);
  const expand = await waitFor(() => {
    const btn = screen.getByRole("button", { name: "Expand diagram" });
    expect(btn.hasAttribute("disabled")).toBe(false);
    return btn;
  });
  expand.click();
  const dialog = await screen.findByRole("dialog", { name: "Diagram" });
  const stage = dialog.querySelector(".mermaid-stage") as HTMLDivElement;
  Object.defineProperty(stage, "clientWidth", { configurable: true, value: 1200 });
  Object.defineProperty(stage, "clientHeight", { configurable: true, value: 800 });
  stage.getBoundingClientRect = () => ({ left: 0, top: 0, right: 1200, bottom: 800, width: 1200, height: 800, x: 0, y: 0, toJSON: () => ({}) });

  const fitBtn = screen.getByRole("button", { name: "Fit" });
  fitBtn.click();
  await new Promise((r) => requestAnimationFrame(() => r(null)));
  const level = screen.getByRole("button", { name: "Actual size" });
  expect(level.textContent).toBe("100%");

  stage.dispatchEvent(new WheelEvent("wheel", { bubbles: true, cancelable: true, ctrlKey: true, deltaY: -50, clientX: 600, clientY: 400 }));
  await new Promise((r) => requestAnimationFrame(() => r(null)));
  expect(Number.parseInt(level.textContent ?? "0", 10)).toBeGreaterThan(150);

  dialog.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, cancelable: true, key: "0", ctrlKey: true }));
  await new Promise((r) => requestAnimationFrame(() => r(null)));
  expect(level.textContent).toBe("100%");
});
