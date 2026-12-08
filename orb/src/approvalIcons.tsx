import { TrashIcon } from "./icons";
import type { SecretAccessRequest } from "./bitwardenApi";

/** Icons shared by the approval card and the Secrets / Privileged / Mission access pages. */
export function EyeIcon() {
  return <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5"><path d="M1.5 8S4 3.5 8 3.5 14.5 8 14.5 8 12 12.5 8 12.5 1.5 8 1.5 8z" /><circle cx="8" cy="8" r="2" /></svg>;
}

/** Read, write, delete or move, as an icon with its label. */
export function SecretKindIcon(p: { request: SecretAccessRequest }) {
  const title = () => ({ write: "Write", delete: "Delete", move: "Move" } as Record<string, string>)[p.request.kind] ?? "Read";
  return <span class="secret-kind" title={title()} aria-label={title()}>
    {p.request.kind === "delete" ? <TrashIcon /> : p.request.kind === "read" ? <EyeIcon /> : <PencilIcon />}
  </span>;
}

export function PencilIcon() {
  return <svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M11 2.5l2.5 2.5L6 12.5 3 13l.5-3z" /></svg>;
}

export function FingerprintIcon(p: { size?: number }) {
  const size = p.size ?? 16;
  return <svg width={size} height={size} viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round">
    <path d="M3.2 10.6A5.5 5.5 0 0 1 13.5 8c0 1.4-.2 2.8-.6 4.1" />
    <path d="M5.1 12.6A7.5 7.5 0 0 0 5.8 8a2.2 2.2 0 0 1 4.4 0c0 1.9-.3 3.6-1 5.2" />
    <path d="M8 8c0 2.2-.5 4.2-1.4 5.8" />
    <path d="M2.6 6.8A5.5 5.5 0 0 1 4.8 3.6" />
  </svg>;
}
