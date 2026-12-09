import { compactionAction, contextTokens, COMPACTION_PAUSE } from "./guard.mjs";

// A result returned by session_before_compact is appended by Pi itself as a
// normal compaction entry. This makes the bounded recovery atomic with its
// marker and lets a resumed/forked session replay its own branch.
export default function installPiGuard(pi) {
  pi.on("session_before_compact", async (event, ctx) => {
    const { branchEntries, preparation } = event;
    const window = ctx.model?.contextWindow;
    const reserve = preparation.settings.reserveTokens;
    if (!window || event.reason === "manual" || event.customInstructions !== undefined) return;
    if (!event.reason && preparation.tokensBefore < window - reserve) return; // Pi 0.73
    const records = [];
    let checkpoint = -1;
    let lastModelMatches = true;
    for (const [i, entry] of branchEntries.entries()) {
      if (entry.type === "model_change") {
        lastModelMatches = entry.provider === ctx.model.provider && entry.modelId === ctx.model.id;
      } else if (entry.type === "compaction") {
        records.length = 0;
        checkpoint = -1;
        if (!lastModelMatches) continue;
        checkpoint = i;
        records.push({kind: entry.details?.orbContextRebuilt ? "rebuild" : "summary"});
      } else if (entry.type === "message") {
        const m = entry.message;
        if (m.role !== "assistant") continue;
        lastModelMatches = m.model === ctx.model.id && m.provider === ctx.model.provider;
        if (!lastModelMatches || m.stopReason === "error" || m.stopReason === "aborted" || !m.usage) continue;
        const u = m.usage;
        records.push({kind: "ordinary", tokens: contextTokens(u.totalTokens,u.input,u.output,u.cacheRead,u.cacheWrite)});
      }
    }
    const action = compactionAction(records, window, reserve);
    if (action === "summarize") return;
    if (action === "pause") {
      ctx.ui.notify(COMPACTION_PAUSE, "error");
      ctx.abort();
      return { cancel: true };
    }
    const old = branchEntries[checkpoint];
    // Preserve every exchange since the summary. If a retained call is still
    // awaiting its result, its initiating assistant message must survive too.
    const outstanding = new Map();
    let start = checkpoint + 1;
    const retained = branchEntries.findIndex(entry => entry.id === old.firstKeptEntryId);
    for (let i = retained < 0 ? 0 : retained; i < branchEntries.length; i++) {
      const entry = branchEntries[i];
      if (entry.type !== "message") continue;
      const m = entry.message;
      if (m.role === "assistant" && Array.isArray(m.content)) {
        for (const block of m.content) if (block.type === "toolCall") outstanding.set(block.id, i);
      } else if (m.role === "toolResult") {
        const call = outstanding.get(m.toolCallId);
        if (call !== undefined && i > checkpoint) start = Math.min(start, call);
        outstanding.delete(m.toolCallId);
      }
    }
    for (const i of outstanding.values()) start = Math.min(start, i);
    const first = branchEntries[start]?.id;
    if (!first) {
      ctx.ui.notify(COMPACTION_PAUSE, "error");
      ctx.abort();
      return { cancel: true };
    }
    return {compaction: {
      summary: old.summary, firstKeptEntryId: first, tokensBefore: preparation.tokensBefore,
      details: { ...old.details, orbContextRebuilt: true },
    }};
  });
}
