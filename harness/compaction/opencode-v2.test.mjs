import test from "node:test";
import assert from "node:assert/strict";
import plugin from "./opencode-v2.mjs";

const model = { providerID: "builtin", id: "infistar/gemini-4-carbon" };
const checkpoint = { id: "msg_1", type: "compaction", reason: "auto", status: "completed", model, summary: "Persisted summary" };
const run = (tokens, id) => ({
  id, type: "assistant", model, content: [],
  tokens: { input: 3663, cache: { read: tokens - 3963, write: 0 }, output: 100, reasoning: 200 },
});

async function request(messages) {
  let hook;
  await plugin.setup({
    session: { context: async () => messages, hook: async (_, cb) => { hook = cb; } },
    model: { list: async () => ({ data: [{ ...model, limit: { context: 200000, output: 32000 } }] }) },
  });
  const event = { sessionID: "incident", model };
  await hook(event);
  return event.result;
}

test("rebuilds the Carbon checkpoint once and pauses across reconnect", async () => {
  const ordinary = run(226489, "msg_2");
  ordinary.content.push({ type: "tool", state: { status: "completed", content: [{ type: "text", text: "result" }] } });
  const rebuilt = await request([checkpoint, ordinary]);
  assert.equal(rebuilt.summary, checkpoint.summary);
  assert.equal(rebuilt.metadata.keepID, ordinary.id);
  await assert.rejects(request([{ ...checkpoint, metadata: rebuilt.metadata }, run(229194, "msg_3")]), /context/i);
});

test("rearms on a fitting ordinary request before later growth", async () => {
  assert.equal(await request([checkpoint, run(30000, "msg_2"), run(231542, "msg_3")]), undefined);
});

test("preserves manual compaction and refuses to discard unresolved tools", async () => {
  const ordinary = run(226489, "msg_2");
  assert.equal(await request([checkpoint, ordinary, { type: "compaction", reason: "manual", status: "running" }]), undefined);
  ordinary.content.push({ type: "tool", state: { status: "running" } });
  await assert.rejects(request([checkpoint, ordinary]), /context/i);
});
