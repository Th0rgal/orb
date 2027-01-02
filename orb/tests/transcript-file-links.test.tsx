import { describe, expect, it, vi } from "vitest";
import { fireEvent, render, waitFor } from "@solidjs/testing-library";
import { MdView } from "../src/Markdown";
import { FileReferenceContext, type ReferenceResolver } from "../src/fileReferenceContext";
import { downloadFileBlob, downloadFileChunks, type FileOp, type FileRef } from "../src/fileResources";

// The reply from the bug report: an OpenCode mission on a fleet node linked the jar it built.
const JAR = "/var/lib/sandboxed-node/63f51d2e-3d3b-4b8c-9a93-7f711c74fd74/oraxen/build/libs/oraxen-1.222.1.jar";
const jarRef: FileRef = { source: "workspace", path: "oraxen/build/libs/oraxen-1.222.1.jar", name: "oraxen-1.222.1.jar", kind: "file", size: 2950836 };

const resolverWith = (over: Partial<ReferenceResolver>): ReferenceResolver => ({
  resolve: vi.fn(async () => [jarRef]),
  open: vi.fn(),
  search: vi.fn(),
  download: vi.fn(async () => {}),
  ...over,
});

const hrefs = (root: Element) => [...root.querySelectorAll("[href]")].map((el) => el.getAttribute("href") ?? "");

describe("file links in mission replies", () => {
  it("renders a file:// link as a file link with a download button, never a file: href", async () => {
    const resolver = resolverWith({});
    const { container, getByRole } = render(() => (
      <FileReferenceContext.Provider value={resolver}>
        <MdView text={`[oraxen-1.222.1.jar](file://${JAR})`} />
      </FileReferenceContext.Provider>
    ));
    await waitFor(() => expect(getByRole("button", { name: "oraxen-1.222.1.jar" })).toBeTruthy());
    expect(getByRole("button", { name: "Download oraxen-1.222.1.jar" })).toBeTruthy();
    expect(resolver.resolve).toHaveBeenCalledWith(JAR);
    expect(hrefs(container)).toEqual([]);
    expect(container.innerHTML).not.toMatch(/file:/i);
  });

  it.each([
    ["an absolute path", `[jar](${JAR})`, JAR],
    ["a workspace-relative path", "[jar](oraxen/build/libs/oraxen-1.222.1.jar)", "oraxen/build/libs/oraxen-1.222.1.jar"],
    ["a ./ relative path", "[jar](./build/oraxen.jar)", "./build/oraxen.jar"],
    ["a percent-encoded path", "[jar](out/my%20build%20%C3%A9t%C3%A9.jar)", "out/my build été.jar"],
    ["a name with a stray percent sign", "[jar](out/100%.jar)", "out/100%.jar"],
    ["a file without an extension", "[jar](Makefile)", "Makefile"],
  ])("links %s through the workspace resolver", async (_label, text, raw) => {
    const resolver = resolverWith({});
    const { container, getByRole } = render(() => (
      <FileReferenceContext.Provider value={resolver}><MdView text={text} /></FileReferenceContext.Provider>
    ));
    await waitFor(() => expect(getByRole("button", { name: "jar" })).toBeTruthy());
    expect(resolver.resolve).toHaveBeenCalledWith(raw);
    expect(hrefs(container)).toEqual([]);
  });

  it("still drops script, data and remote-host file URLs", () => {
    const resolver = resolverWith({});
    const { container } = render(() => (
      <FileReferenceContext.Provider value={resolver}>
        <MdView text={"[a](javascript:alert(1)) [b](data:text/html;base64,PHNjcmlwdD4=) [c](file://evil.example/x.jar) [d](vbscript:msgbox) [e](https://example.com/e.jar)"} />
      </FileReferenceContext.Provider>
    ));
    expect(hrefs(container)).toEqual(["https://example.com/e.jar"]);
    expect(container.querySelectorAll("[role=button], .file-link-download")).toHaveLength(0);
    expect(resolver.resolve).not.toHaveBeenCalled();
  });

  it("downloads the resolved file when the download button is clicked", async () => {
    const resolver = resolverWith({});
    const { getByRole } = render(() => (
      <FileReferenceContext.Provider value={resolver}>
        <MdView text={`[oraxen-1.222.1.jar](file://${JAR})`} />
      </FileReferenceContext.Provider>
    ));
    await waitFor(() => expect(getByRole("button", { name: "oraxen-1.222.1.jar" }).classList.contains("file-link-unresolved")).toBe(false));
    fireEvent.click(getByRole("button", { name: "Download oraxen-1.222.1.jar" }));
    await waitFor(() => expect(resolver.download).toHaveBeenCalledExactlyOnceWith(jarRef));
    expect(resolver.open).not.toHaveBeenCalled();
  });

  it("says inline when the file is missing, and Retry looks it up again", async () => {
    let present = false;
    const resolve = vi.fn(async (_raw: string, _fresh?: boolean) => (present ? [jarRef] : []));
    const resolver = resolverWith({ resolve });
    const { getByRole, queryByRole } = render(() => (
      <FileReferenceContext.Provider value={resolver}>
        <MdView text={`[oraxen-1.222.1.jar](file://${JAR})`} />
      </FileReferenceContext.Provider>
    ));
    const link = await waitFor(() => getByRole("button", { name: "oraxen-1.222.1.jar" }));
    await waitFor(() => expect(resolve).toHaveBeenCalledTimes(1));
    expect(link.classList.contains("file-link-unresolved")).toBe(true);
    fireEvent.click(getByRole("button", { name: "Download oraxen-1.222.1.jar" }));
    const alert = await waitFor(() => getByRole("alert"));
    expect(alert.textContent).toContain("Not found in this mission's workspace");
    expect(resolve).toHaveBeenLastCalledWith(JAR, true);
    expect(resolver.download).not.toHaveBeenCalled();
    present = true;
    fireEvent.click(getByRole("button", { name: "Retry" }));
    await waitFor(() => expect(resolver.download).toHaveBeenCalledExactlyOnceWith(jarRef));
    await waitFor(() => expect(queryByRole("alert")).toBeNull());
  });

  it("shows a refused or failed download inline with Retry", async () => {
    const download = vi.fn()
      .mockRejectedValueOnce(new Error("File is unavailable"))
      .mockResolvedValueOnce(undefined);
    const resolver = resolverWith({ download });
    const { getByRole, queryByRole } = render(() => (
      <FileReferenceContext.Provider value={resolver}><MdView text={`[jar](file://${JAR})`} /></FileReferenceContext.Provider>
    ));
    await waitFor(() => expect(getByRole("button", { name: "jar" }).classList.contains("file-link-unresolved")).toBe(false));
    fireEvent.click(getByRole("button", { name: "Download oraxen-1.222.1.jar" }));
    expect((await waitFor(() => getByRole("alert"))).textContent).toContain("File is unavailable");
    fireEvent.click(getByRole("button", { name: "Retry" }));
    await waitFor(() => expect(download).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(queryByRole("alert")).toBeNull());
  });

  it("keeps prose mentions plain until they resolve, and hides download without a saver", async () => {
    const resolver = resolverWith({ resolve: vi.fn(async () => []), download: undefined });
    const { container } = render(() => (
      <FileReferenceContext.Provider value={resolver}>
        <MdView text={"Built `oraxen.jar` and [the jar](build/oraxen.jar)."} />
      </FileReferenceContext.Provider>
    ));
    await waitFor(() => expect(resolver.resolve).toHaveBeenCalledTimes(2));
    expect(container.querySelectorAll("[role=button]")).toHaveLength(1);
    expect(container.querySelector(".file-link-download")).toBeNull();
  });
});

describe("downloadFileChunks", () => {
  const fileOf = (bytes: number[], chunk = 2) => vi.fn(async (_source: string, op: FileOp) => {
    const offset = op.offset ?? 0;
    const part = bytes.slice(offset, offset + chunk);
    return { bytes: part, next: offset + part.length, size: bytes.length };
  });

  it("assembles the file from binary chunks and reports progress", async () => {
    const call = fileOf([1, 2, 3, 4, 5]);
    const progress: number[] = [];
    const chunks = await downloadFileChunks(call, jarRef, { onProgress: (received) => progress.push(received) });
    expect(chunks.flatMap((chunk) => [...chunk])).toEqual([1, 2, 3, 4, 5]);
    expect(call.mock.calls.map(([, op]) => op.offset)).toEqual([0, 2, 4]);
    expect(call.mock.calls.every(([source, op]) => source === "workspace" && op.action === "download" && op.path === jarRef.path)).toBe(true);
    expect(progress).toEqual([2, 4, 5]);
  });

  it("refuses a file over the limit before fetching more of it", async () => {
    const call = fileOf([1, 2, 3, 4, 5]);
    await expect(downloadFileBlob(call, jarRef, { limit: 4 })).rejects.toThrow(/too big/);
    expect(call).toHaveBeenCalledTimes(1);
  });

  it("rejects a short or malformed chunk instead of saving a truncated file", async () => {
    const call = vi.fn(async () => ({ bytes: [1], next: 3, size: 5 }));
    await expect(downloadFileBlob(call, jarRef)).rejects.toThrow("Incomplete file download");
  });

  it("saves an empty file", async () => {
    const blob = await downloadFileBlob(vi.fn(async () => ({ bytes: [], next: 0, size: 0 })), jarRef);
    expect(blob.size).toBe(0);
  });
});

it.each(["dir.v1#2/notes.md:10", "dir%201/notes.md"])("passes literal code path %s to the resolver without URL interpretation", async raw => {
  const resolver = resolverWith({});
  render(() => (
    <FileReferenceContext.Provider value={resolver}>
      <MdView text={"`" + raw + "`"} />
    </FileReferenceContext.Provider>
  ));
  await waitFor(() => expect(resolver.resolve).toHaveBeenCalledWith(raw, false, false));
});
