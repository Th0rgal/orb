// Save only the anchor and immutable identities, never a second copy of text
// or a reusable completion decision. The transcript record owns the rows.
export interface AnswerCheckpoint {
  scope: string;
  through: number;
  terminal: string;
  outcome: string;
  message?: string;
  storedId?: number;
  eventId?: string;
  retry: boolean;
  reanchor?: boolean;
}

// A single, explicitly selected mission in this window. Closing the window
// or removing the entry returns the client to observation only.
export function canaryEnabled(id: string) {
  try { return sessionStorage.getItem("orb.answerRecovery.canary") === id; }
  catch { return false; }
}
