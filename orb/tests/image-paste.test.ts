import { afterEach, describe, expect, it, vi } from "vitest";
import { readImagePaste } from "../src/imageAttachments";

const PNG = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABh6FO1AAAAABJRU5ErkJggg=="), c => c.charCodeAt(0));

afterEach(() => vi.unstubAllGlobals());

describe("readImagePaste", () => {
  it("pastes the text when an embedded remote image cannot be fetched", async () => {
    // WebKit rejects a blocked cross-origin fetch with a bare TypeError("Load failed").
    vi.stubGlobal("fetch", vi.fn(async () => { throw new TypeError("Load failed"); }));
    const html = `<p><img src="https://example.invalid/avatar.png">JD Choi</p><p>and Rossa Hsieh</p>`;
    const result = await readImagePaste(html, "JD Choi\nand Rossa Hsieh", [], 1);
    expect(result.text).toBe("JD Choi\nand Rossa Hsieh");
    expect(result.images).toEqual([]);
    expect(result.skipped).toHaveLength(1);
    expect(result.skipped[0]).not.toMatch(/Load failed/);
  });

  it("keeps the readable image and its place when another one is unreachable", async () => {
    vi.stubGlobal("fetch", vi.fn(async (src: string) => {
      if (src.includes("ok.png")) return new Response(PNG, {status: 200, headers: {"Content-Type": "image/png"}});
      return new Response("nope", {status: 403});
    }));
    const html = `<p>before <img src="https://example.invalid/ok.png"> middle <img src="https://example.invalid/blocked.png"> after</p>`;
    const result = await readImagePaste(html, "before  middle  after", [], 3);
    expect(result.images).toHaveLength(1);
    expect(result.images[0].reference).toBe(3);
    expect(result.text).toBe("before [Image #3] middle  after");
    expect(result.skipped).toHaveLength(1);
  });

  it("skips an embedded image of an unsupported type instead of failing the paste", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response("<svg/>", {status: 200, headers: {"Content-Type": "image/svg+xml"}})));
    const result = await readImagePaste(`<p><img src="https://example.invalid/a.svg">Name</p>`, "Name", [], 1);
    expect(result.text).toBe("Name");
    expect(result.images).toEqual([]);
    expect(result.skipped).toEqual(["Use a PNG, JPEG, WebP or GIF image."]);
  });

  it("reports a placeholder without bytes and still pastes the text", async () => {
    const html = `<div>Hello<span data-proton-embedded="1"></span> world</div>`;
    const result = await readImagePaste(html, "Hello world", [], 1);
    expect(result.text).toBe("Hello world");
    expect(result.skipped[0]).toMatch(/Proton Mail/);
  });

  it("returns plain text untouched when the markup has no image", async () => {
    const result = await readImagePaste("<p>just text</p>", "just text", [], 1);
    expect(result).toEqual({text: "just text", images: [], skipped: []});
  });
});
