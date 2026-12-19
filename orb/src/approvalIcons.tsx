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
  return (
    <svg
      width={p.size ?? 16}
      height={p.size ?? 16}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12 12c0 3.1-.5 6-1.5 8.6" />
      <path d="M7.6 19.3c.8-2.1 1.2-4.6 1.2-7.3a3.2 3.2 0 0 1 6.4 0c0 2.9-.4 5.6-1.2 8" />
      <path d="M4.7 16.6c.6-1.4.9-3 .9-4.6a6.4 6.4 0 0 1 12.8 0c0 2.3-.3 4.5-.9 6.5" />
      <path d="M2.6 13.7a9.7 9.7 0 0 1-.2-1.7 9.6 9.6 0 0 1 19.2 0c0 1.1-.1 2.2-.3 3.2" />
    </svg>
  );
}
