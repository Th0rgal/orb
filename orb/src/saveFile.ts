import { nativeInvoke } from "./native";

const base64 = async (blob: Blob) => {
  const bytes = new Uint8Array(await blob.arrayBuffer());
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
};

/** A name safe to offer in a save dialog: the last path segment, without control or reserved characters. */
export function saveFileName(label: string, fallback = "file"): string {
  return (label.split(/[\\/]/).at(-1) ?? "").replace(/[\0-\x1f:*?"<>|#]/g, "").trim() || fallback;
}

/** Saves bytes to the user's computer: the native Save dialog in Orb desktop (the user picks
 * the path; the webview never names one), a browser download elsewhere. Resolves false when
 * the user cancels. */
export async function saveBlob(blob: Blob, name: string): Promise<boolean> {
  const invoke = nativeInvoke();
  if (invoke) return (await invoke<string | null>("save_file_as", { name, dataBase64: await base64(blob) })) !== null;
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  return true;
}
