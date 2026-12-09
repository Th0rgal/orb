import { readFileSync } from "node:fs";

// Feed durable session receipts in chronological order. Zero usage is unknown,
// including on an aborted request. A summary's own usage never rearms the guard.
export function compactionAction(records, window, reserve) {
  const budget = window - reserve;
  for (let i = records.length - 1; i >= 0; i--) {
    const record = records[i];
    if (record.kind === "rebuild") return "pause";
    if (record.kind === "summary") return "rebuild";
    if (record.kind === "ordinary" && record.tokens > 0 && record.tokens < budget) return "summarize";
  }
  return "summarize";
}

export const COMPACTION_PAUSE = readFileSync(new URL("./pause.txt", import.meta.url), "utf8").trim();

export function contextTokens(total, input, output, cacheRead, cacheWrite) {
  return total || (input || 0) + (output || 0) + (cacheRead || 0) + (cacheWrite || 0);
}
