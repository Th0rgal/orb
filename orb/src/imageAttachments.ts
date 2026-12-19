import { isAutoManagedTarget, missionAssignedNode } from "./machines/nodes";
import { rememberImagePreview, imagePreviewScope } from "./imagePreviews";
import { api, getApiUrl, connectionVersion, type Mission } from "./api";
import { writeLocalFiles } from "./localAgents";
import { messageImages } from "./messageImages";

export interface DraftImage {
  id: string;
  name: string;
  type: string;
  dataUrl: string;
  reference?: number;
  /** Already staged on disk or Core (e.g. when editing a queued message); reused on save without re-uploading. */
  uploadedPath?: string;
}
export const IMAGE_LIMIT = 10 * 1024 * 1024;
export const IMAGE_COUNT = 8;
const extensions: Record<string,string> = { "image/png":"png", "image/jpeg":"jpg", "image/webp":"webp", "image/gif":"gif" };
const mimeByExt: Record<string,string> = { png:"image/png", jpg:"image/jpeg", jpeg:"image/jpeg", webp:"image/webp", gif:"image/gif" };

export function nextImageReference(images: Pick<DraftImage, "reference">[], text = ""): number {
  let max = 0;
  for (const image of images) {
    if (typeof image.reference === "number" && Number.isFinite(image.reference) && image.reference > max) {
      max = image.reference;
    }
  }
  for (const match of text.matchAll(/\[Image #(\d+)\]/gi)) {
    const n = Number(match[1]);
    if (Number.isFinite(n) && n > max) max = n;
  }
  return max + 1;
}

export function extractDraftImages(rawText: string): { text: string; images: DraftImage[] } {
  const parsed = messageImages(rawText);
  if (!parsed.paths.length) return { text: rawText, images: [] };
  const images: DraftImage[] = parsed.paths.map((path, index) => {
    const inline = /^data:(image\/(?:png|jpeg|webp|gif));base64,/i.exec(path);
    const ext = path.split(".").at(-1)?.toLowerCase() ?? "";
    const name = inline
      ? `image-${index + 1}.${extensions[inline[1].toLowerCase()] ?? "png"}`
      : (path.split("/").pop() || `image-${index + 1}.png`);
    return {
      id: `uploaded:${parsed.references[index]}:${path}`,
      name,
      type: inline ? inline[1].toLowerCase() : (mimeByExt[ext] ?? "image/png"),
      dataUrl: inline ? path : "",
      reference: parsed.references[index],
      uploadedPath: inline ? undefined : path,
    };
  });
  return { text: parsed.text, images };
}

export async function readImage(file: File): Promise<DraftImage> {
  if (!extensions[file.type]) throw new Error("Use a PNG, JPEG, WebP or GIF image.");
  if (file.size > IMAGE_LIMIT) throw new Error("Images can be up to 10 MB each.");
  const dataUrl = await new Promise<string>((resolve,reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result));
    reader.onerror = () => reject(new Error("Couldn’t read the image. Try pasting it again."));
    reader.readAsDataURL(file);
  });
  const id = crypto.randomUUID();
  return { id, name: `image-${id}.${extensions[file.type]}`, type: file.type, dataUrl };
}
export function imagePrompt(text: string, paths: string[], images: Pick<DraftImage, "reference">[] = []): string {
  return [text, ...paths.map((path, index) => `${images[index]?.reference ? `[Image #${images[index].reference}] ` : ""}[Uploaded: ${path}]`)].filter(Boolean).join("\n\n");
}
export async function stageLocalImages(root: string, images: DraftImage[]): Promise<string[]> {
  if (!images.length) return [];
  const scope = imagePreviewScope(getApiUrl(), connectionVersion(), "local");
  const pendingIndices: number[] = [];
  const files: Array<{ rel: string; content: string; encoding: "base64" }> = [];
  for (let i = 0; i < images.length; i++) {
    const image = images[i];
    if (image.uploadedPath) continue;
    pendingIndices.push(i);
    files.push({ rel: `.paloma/images/${image.name}`, content: image.dataUrl.split(",")[1], encoding: "base64" });
  }
  if (files.length) await writeLocalFiles(root, files);
  const paths = images.map(image => image.uploadedPath ?? "");
  files.forEach((file, idx) => {
    const originalIndex = pendingIndices[idx];
    const path = `${root}/${file.rel}`;
    rememberImagePreview(scope, path, images[originalIndex].dataUrl);
    paths[originalIndex] = path;
  });
  return paths;
}
export async function stageRemoteImages(images: DraftImage[], mission?: Mission | null, destination?: string): Promise<string[]> {
  const node = destination ?? missionAssignedNode(mission) ?? "core";
  const version = connectionVersion();
  const scope = imagePreviewScope(getApiUrl(), version, node);
  return Promise.all(images.map(async image => {
    if (image.uploadedPath) return image.uploadedPath;
    if (node !== "core") {
      const uploadNode = isAutoManagedTarget(node) ? "core" : node;
      const result = await api<{path:string}>("/api/uploads", {method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify({node_id:uploadNode,name:image.name,data_base64:image.dataUrl.split(",")[1]})});
      if (!result?.path) throw new Error("Image upload did not return a file path. Your draft is kept.");
      if (version !== connectionVersion()) throw new Error("The backend changed. Your draft is kept.");
      rememberImagePreview(scope, result.path, image.dataUrl);
      return result.path;
    }
    const form = new FormData();
    const bytes = Uint8Array.from(atob(image.dataUrl.split(",")[1]), char => char.charCodeAt(0));
    form.append("file", new Blob([bytes], {type:image.type}), image.name);
    const query = new URLSearchParams({path:"./context/"});
    if (mission?.workspace_id) query.set("workspace_id", mission.workspace_id);
    if (mission) query.set("mission_id", mission.id);
    const result = await api<{path:string}>(`/api/fs/upload?${query}`, {method:"POST",body:form});
    if (!result?.path) throw new Error("Image upload did not return a file path. Your draft is kept.");
    if (version !== connectionVersion()) throw new Error("The backend changed. Your draft is kept.");
    rememberImagePreview(scope, result.path, image.dataUrl);
    return result.path;
  }));
}

// Parse inert clipboard HTML: never mount pasted markup or execute its scripts.
export async function readImagePaste(html: string, plain: string, files: File[], firstReference: number) {
  const doc = new DOMParser().parseFromString(html, "text/html");
  doc.querySelectorAll("script,style,template").forEach(node => node.remove());
  const embedded = Array.from(doc.querySelectorAll("img, [data-proton-embedded]"));
  const images: DraftImage[] = [];
  // Embedded images whose bytes could not be read. The paste still goes through without them:
  // a web page's unreachable avatar must never cost the user the text they copied.
  const skipped: string[] = [];
  const remaining = [...files];
  const add = async (file: File) => {
    if (images.length >= IMAGE_COUNT) throw new Error(`Attach up to ${IMAGE_COUNT} images at a time.`);
    const image = await readImage(file);
    image.reference = firstReference + images.length;
    images.push(image);
    return `[Image #${image.reference}]`;
  };
  for (const element of embedded) {
    const src = element.getAttribute("src") ?? "";
    let file: File | undefined;
    // Clipboard files accompany cid:/file: images; prefer those bytes when available.
    if (remaining.length) file = remaining.shift();
    else if (/^(data:image\/|https?:\/\/|blob:)/i.test(src)) {
      // A remote image is often refused (CORS, offline, timeout): the fetch rejects with a bare
      // "Load failed". That is a skipped image, not a failed paste.
      try {
        const response = await fetch(src, {credentials: "omit", signal: AbortSignal.timeout(10000)});
        if (response.ok) {
          const blob = await response.blob();
          const type = blob.type || (response.headers.get("content-type") ?? "").split(";")[0].trim();
          if (type.startsWith("image/")) file = new File([blob], "pasted-image", {type});
        }
      } catch { /* skipped below */ }
      if (!file) skipped.push("Couldn’t read an embedded image. Copy the image itself or attach it separately.");
    }
    if (!file) {
      if (!/^(data:image\/|https?:\/\/|blob:)/i.test(src)) skipped.push(element.hasAttribute("data-proton-embedded")
        ? "Proton Mail copied a placeholder instead of the image. Copy the image itself or attach it separately."
        : "The clipboard didn’t include the embedded image’s bytes. Copy the image itself or attach it separately.");
      element.remove();
      continue;
    }
    // An embedded image of an unsupported kind or size (an SVG avatar, say) is skipped too.
    try { element.replaceWith(doc.createTextNode(await add(file))); }
    catch (e) { skipped.push(e instanceof Error ? e.message : String(e)); element.remove(); }
  }
  const render = (node: Node): string => {
    if (node.nodeType === Node.TEXT_NODE) return node.textContent ?? "";
    if (!(node instanceof Element)) return "";
    if (node.tagName === "BR") return "\n";
    const content = Array.from(node.childNodes).map(render).join("");
    return /^(P|DIV|LI|TR|H[1-6]|BLOCKQUOTE|PRE)$/.test(node.tagName) ? content + "\n" : content;
  };
  // With no image read from the markup, the clipboard's own plain text is the faithful paste.
  let text = embedded.length && (images.length || !plain) ? render(doc.body).replace(/\n{3,}/g, "\n\n").trim() : plain;
  if (images.length + remaining.length > IMAGE_COUNT) throw new Error(`Attach up to ${IMAGE_COUNT} images at a time.`);
  const trailing = await Promise.all(remaining.map(readImage));
  for (const image of trailing) {
    image.reference = firstReference + images.length;
    images.push(image);
    text += `${text ? "\n" : ""}[Image #${image.reference}]`;
  }
  return {text, images, skipped};
}
