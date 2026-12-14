import { createSignal } from "solid-js";

// The fork dialog owns the handoff lifecycle. Until it loads, there are no
// in-memory handoffs to present. Once loaded, route changes and startup
// receipts still read its signals synchronously, without an async race.
type TransferAccess = Pick<typeof import("./forkTransfer"),
  "transferForSource" | "transferForDestination" | "observeTransferDestination">;

export const [transferAccess, registerTransferAccess] = createSignal<TransferAccess>();
