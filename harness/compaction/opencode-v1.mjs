import { writeFileSync } from "node:fs";
import { compactionAction, contextTokens, COMPACTION_PAUSE } from "./guard.mjs";

function finishedSummary(info) {
  return info.role === "assistant" && info.summary && info.finish && !info.error;
}

// OpenCode reorders a retained pre-summary tail *after* the summary when
// building provider input. Keep the durable transcript intact. The newest
// tool exchange and any unresolved tools stay indivisible.
export function boundRetainedTail(messages) {
  const index = messages.findLastIndex(({ info }) => finishedSummary(info));
  if (index < 0) return;
  const summary = messages[index].info;
  const retained = messages.slice(index + 1).filter(({ info }) => info.id < summary.parentID);
  const recentTool = retained.findLast(({ parts }) => parts.some(part => part.type === "tool"));
  const keep = new Set([recentTool]);
  for (const msg of retained) {
    if (msg.parts.some(p => p.type === "tool" && ["pending", "running"].includes(p.state?.status))) keep.add(msg);
  }
  // Recover the latest user request with its adjacent recent history when it
  // fits. A large tool exchange already preserved above consumes this budget.
  let bytes = 0;
  for (const item of keep) if (item) bytes += Buffer.byteLength(JSON.stringify(item.parts));
  for (let i = retained.length - 1; i >= 0; i--) {
    const item = retained[i];
    if (keep.has(item)) continue;
    bytes += Buffer.byteLength(JSON.stringify(item.parts));
    if (bytes > 16_384) break;
    keep.add(item);
  }
  const drop = new Set(retained.filter(item => !keep.has(item)));
  for (let i = messages.length - 1; i > index; i--) if (drop.has(messages[i])) messages.splice(i, 1);
}

export default async function openCodeV1({ client }) {
  return {
    "experimental.chat.messages.transform": async (_input, output) => boundRetainedTail(output.messages),
    "experimental.session.compacting": async ({ sessionID }) => {
      // The public API returns the persisted branch; reconnects and restarts
      // observe the same checkpoint without an independent mutable counter.
      const page = before => client.session.messages({
        path: { id: sessionID },
        query: { limit: 16, ...(before ? { before } : {}) },
        throwOnError: true,
      });
      let result = await page();
      // OpenCode's task queue chooses the newest compaction part after the
      // last finished assistant. On resume its parent/model is the latest
      // user input, which can be newer than the queued compaction marker.
      let model;
      let task;
      while (!task) {
        for (let i = result.data.length - 1; i >= 0; i--) {
          const {info, parts} = result.data[i];
          if (info.role === "assistant" && info.finish) return;
          if (info.role !== "user") continue;
          model ??= info.model;
          task = parts.findLast(part => part.type === "compaction");
          if (task) break;
        }
        if (!task) {
          const cursor = result.response?.headers.get("x-next-cursor");
          if (!cursor) return;
          result = await page(cursor);
        }
      }
      if (!task.auto || !model) return;
      const cfg = JSON.parse(process.env.OPENCODE_CONFIG_CONTENT || "{}");
      const limits = cfg.provider?.[model.providerID]?.models?.[model.modelID]?.limit;
      if (!limits) return;
      // Same ceiling as OpenCode 1.x SessionCompaction.usable for a model
      // whose limit declares context and output (Orb declares both).
      const cap = Number(process.env.OPENCODE_EXPERIMENTAL_OUTPUT_TOKEN_MAX);
      const reserve = Math.min(limits.output, cap > 0 ? cap : 32_000);
      while (true) {
        const records = [];
        for (const {info} of result.data) {
          if (info.modelID !== model.modelID || info.providerID !== model.providerID) continue;
          // The first ordinary request after this checkpoint has already been
          // rebuilt by the transform above, even if its usage was unavailable.
          if (finishedSummary(info)) records.push({kind: "rebuild"});
          else if (info.role === "assistant" && info.finish && !info.error && !info.summary) {
            const t = info.tokens;
            const tokens = contextTokens(t.total, t.input, t.output, t.cache?.read, t.cache?.write);
            records.push({kind: "ordinary", tokens});
          }
        }
        if (compactionAction(records, limits.context, reserve) === "pause") {
          // 1.x converts hook errors to UnknownError at its protocol boundary.
          // Only the root session of this invocation owns the launcher's receipt.
          const receipt = process.env.ORB_COMPACTION_RECEIPT;
          if (receipt) {
            const session = await client.session.get({path: {id: sessionID}, throwOnError: true});
            if (session.data?.id === sessionID && !session.data.parentID) writeFileSync(receipt, sessionID);
          }
          throw new Error(COMPACTION_PAUSE);
        }
        if (records.some(r => r.kind === "ordinary" && r.tokens > 0 && r.tokens < limits.context - reserve)) return;
        const cursor = result.response?.headers.get("x-next-cursor");
        if (!cursor) return;
        result = await page(cursor);
      }
    },
  };
}
