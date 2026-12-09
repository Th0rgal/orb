import { compactionAction, COMPACTION_PAUSE } from "./guard.mjs";

// The v2 session API returns the latest durable checkpoint followed by this
// branch's messages. Its cached input, new input and reasoning are disjoint.
const sameModel = (a, b) => a?.providerID === b.providerID && a.id === b.id && a.variant === b.variant;

export default {
  id: "orb.compaction",
  async setup(ctx) {
    await ctx.session.hook("compaction", async (event) => {
      const messages = await ctx.session.context({ sessionID: event.sessionID });
      const checkpoint = messages[0];
      if (checkpoint?.type !== "compaction" || checkpoint.status !== "completed") return;
      if (checkpoint.model && !sameModel(checkpoint.model, event.model)) return;
      if (messages.some(m => m.type === "compaction" && m.status === "running" && m.reason === "manual")) return;

      const { data } = await ctx.model.list();
      const model = data.find(m => m.id === event.model.id && m.providerID === event.model.providerID);
      if (!model) return;
      const window = model.limit.input || model.limit.context;
      if (!(window > 0)) return;
      // OpenCode 2's default compaction buffer (independent of maximum generation length).
      const reserve = Math.max(Math.floor(window * 0.15), window >= 32000 ? 16000 : 0);
      const records = [{ kind: checkpoint.metadata?.orbRebuilt === true ? "rebuild" : "summary" }];
      for (const m of messages.slice(1)) {
        if (m.type !== "assistant" || m.error || !m.tokens || !sameModel(m.model, event.model)) continue;
        const t = m.tokens;
        const tokens = t.input + t.cache.read + t.cache.write + t.output + t.reasoning;
        if (tokens > 0) records.push({ kind: "ordinary", tokens });
      }
      const action = compactionAction(records, window, reserve);
      if (action === "summarize") return;

      // A native/opaque checkpoint cannot be rewritten as plain text. Likewise
      // an unsettled tool exchange cannot be converted to OpenCode's recent text.
      const tail = messages.slice(1).filter(m => m.type !== "compaction");
      const unsettled = tail.some(m => m.type === "assistant" && m.content.some(p =>
        p.type === "tool" && (p.state.status === "running" || p.state.status === "streaming")));
      if (action === "pause" || checkpoint.native?.messages || !checkpoint.summary || unsettled) {
        throw new Error(COMPACTION_PAUSE);
      }
      // Reference the persisted tail. OpenCode reconstructs tool calls and
      // bounded tool results on replay, dropping the previous checkpoint's old tail.
      event.result = {
        summary: checkpoint.summary,
        metadata: { orbRebuilt: true, keepID: tail[0]?.id ?? checkpoint.id },
      };
    }, { providerID: "builtin" });
  },
};
