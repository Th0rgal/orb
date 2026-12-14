import { createSignal } from "solid-js";
import { connectionVersion, getApiUrl, getJwt } from "./api";
import { tokenClaims } from "./tokenClaims";
import { quotaSafeStorage, readString } from "./storage";

// Labels leave folder identity intact, including open files and running agents.
const revisionStore = import.meta.hot?.data?.folderLabelRevision ?? createSignal(0);
if (import.meta.hot?.data) import.meta.hot.data.folderLabelRevision = revisionStore;
const [revision, setRevision] = revisionStore as ReturnType<typeof createSignal<number>>;
const basename = (path: string) => path.split("/").at(-1) ?? path;
function key(slug: string, path: string): string {
  const sub = tokenClaims(getJwt())?.sub;
  const account = typeof sub === "string" ? sub : "default";
  return `orb.folderLabel:${JSON.stringify([getApiUrl(), account, slug, path])}`;
}
export function folderLabel(slug: string, path: string): string {
  revision(); connectionVersion();
  return readString(key(slug, path)) || basename(path);
}
export function setFolderLabel(slug: string, path: string, raw: string): void {
  const label = raw.trim();
  if (!label) throw new Error("Enter a folder name.");
  if (/[\x00-\x1f\x7f]/.test(label)) throw new Error("Use a folder name without control characters.");
  if (label === basename(path)) localStorage.removeItem(key(slug, path));
  else quotaSafeStorage.setItem(key(slug, path), label);
  setRevision(value => value + 1);
}
