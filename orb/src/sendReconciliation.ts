import { kernelAbi } from "./orbKernelAbi";

export type SendKey = { scope: string; id: string };
export type SendIntent = SendKey & { revision: bigint };
type Phase = "pending" | "uncertain" | "rejected" | "accepted";
type Evidence = { kind: "confirmed" | "refused" | "uncertain"; key: SendKey } | null;
const phases: readonly Phase[] = ["pending", "uncertain", "rejected", "accepted"];
const kinds = { confirmed: 1, refused: 2, uncertain: 3 };

/** Compare opaque identifiers before scalar lowering. The caller owns the
 * scope and must apply the draft decision synchronously to this snapshot. */
export function reconcileSend(
  intent: SendIntent,
  phase: Phase,
  evidence: Evidence,
  draft?: Pick<SendIntent, "scope" | "revision">,
) {
  const result = kernelAbi.orb_send_reconcile_step(
    1, phases.indexOf(phase), evidence ? kinds[evidence.kind] : 0,
    Number(Boolean(intent.scope && intent.id)),
    Number(evidence?.key.scope === intent.scope && evidence.key.id === intent.id),
    Number(draft?.scope === intent.scope),
    intent.revision, draft?.revision ?? 0n,
  );
  if (result > 3 && result !== 7) throw new Error("Invalid send reconciliation decision");
  return { phase: phases[result & 3], clear: result === 7 };
}

/** Both inputs belong to the same already-scoped transcript or queue. */
export function confirmsSend(scope: string, id: string, delivered?: string | null): boolean {
  return reconcileSend({ scope, id, revision: 0n }, "pending",
    delivered ? { kind: "confirmed", key: { scope, id: delivered } } : null,
  ).phase === "accepted";
}
