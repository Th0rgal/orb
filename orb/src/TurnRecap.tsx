import { createEffect, createMemo, For, Show } from "solid-js";
import type { Mission } from "./api";
import type { StreamItem } from "./transcriptModel";
import { getCachedInboxDigest, requestInboxDigest, inboxDigestVersion } from "./inboxDigest";
import { DONE_STATUSES, isFailedStatus, isWorking, pendingActivity } from "./missionStatus";
import { isTransientNodeNotice } from "./stream";
import { missionResponseTimestampMs } from "./missionUnread";
import { inboxConfig } from "./inboxSettings";
import { isMermaidLang, parseMarkdownRaw } from "./markdownAst";
import { confirmedGoalRecap } from "./remoteGoal";
import { shouldRequestInboxDigest } from "./inboxPolicy";

const tone: Record<string, string> = { succeeded: "Done", failed: "Failed", interrupted: "Interrupted", waiting: "Waiting", needs_input: "Needs you", decision: "Automatic decision" };

/** Core's fallback digest flattens reply lines and keeps at most 400 Unicode
 * characters. It can stop inside a diagram whose closing fence is still in the transcript. */
function repeatsDiagram(outcome: string, reply: string): boolean {
  if (!/```\s*mermaid\b/i.test(outcome)) return false;
  const flat = reply.split("\n").map(line => line.trim()).filter(Boolean).join(" ");
  if (!flat.startsWith(outcome)) return false;
  if (outcome !== flat && outcome !== Array.from(flat).slice(0, 400).join("").trimEnd()) return false;
  return parseMarkdownRaw(reply).some(block => block.t === "pre" && !block.open && isMermaidLang(block.lang));
}

/** End-of-turn recap under the last answer (Claude Code's next-step box), reusing the
 * Inbox AI summary for this exact response so it costs no extra model call when cached. */
export function TurnRecap(p: { mission?: Mission; items: StreamItem[]; busy: boolean; onDraft: (text: string) => void }) {
  const enabled = createMemo(() => {
    const cfg = inboxConfig();
    return cfg.inboxEnabled !== false && cfg.aiSummary;
  });
  const updatedMs = createMemo(() => (p.mission ? missionResponseTimestampMs(p.mission) : 0));
  const settled = createMemo(() => {
    const m = p.mission;
    if (!m || p.busy || isWorking(m.status)) return false;
    const reason = m.terminal_reason ?? m.execution?.terminal_reason;
    return isFailedStatus(m.status) || (!pendingActivity(m) && reason !== "remote_goal_continuation");
  });
  const lastUser = createMemo(() => {
    for (let i = p.items.length - 1; i >= 0; i--) {
      const it = p.items[i];
      if (it.kind === "user" && !it.queued) return i;
    }
    return -1;
  });
  const latestTurn = createMemo(() => p.items.slice(lastUser() + 1));
  // Require real assistant prose in the latest turn: an error-only failed launch has no answer to recap.
  const answered = createMemo(() => latestTurn().some((i) => i.kind === "text" && !!i.text.trim()));
  const digest = createMemo(() => { inboxDigestVersion(); return enabled() && p.mission && updatedMs() ? getCachedInboxDigest(p.mission.id, updatedMs()) : undefined; });
  // Only the summary of this response, never an older one.
  const current = createMemo(() => { const d = digest(); return d && d.updatedMs === updatedMs() ? d : undefined; });
  const outcome = createMemo(() => {
    const summary = current()?.outcome ?? "";
    const turn = latestTurn();
    for (let i = turn.length - 1; i >= 0; i--) {
      const item = turn[i];
      if (item.kind === "text") {
        const prose = confirmedGoalRecap(summary, item.goalMarkedText);
        return repeatsDiagram(prose, item.text) ? "" : prose;
      }
    }
    return summary;
  });
  const verdict = createMemo(() => {
    const status = (p.mission?.status ?? "").toLowerCase();
    const turn = latestTurn();
    if (isFailedStatus(status) || turn.some((i) => i.kind === "error" && !i.cancelled && !isTransientNodeNotice(i.text))) return "failed";
    if (status === "interrupted" || status === "cancelled" || status === "canceled" || turn.some((i) => i.kind === "error" && i.cancelled)) return "interrupted";
    if (DONE_STATUSES.has(status)) return "succeeded";
    if (status === "blocked") return "needs_input";
    return current()?.verdict ?? "decision";
  });
  createEffect(() => {
    const cfg = inboxConfig();
    const ts = updatedMs();
    if (!p.mission || !settled() || !answered() || !ts || !shouldRequestInboxDigest(cfg, "recap", false, ts)) return;
    requestInboxDigest(p.mission, p.items, ts, 20, "recap");
  });
  // Core returns the entire mission's decision history. A partial transcript
  // without a dated turn boundary cannot attribute any of it to this reply.
  const decisions = createMemo(() => {
    const prompt = p.items[lastUser()];
    if (prompt?.kind !== "user" || !prompt.at) return [];
    const start = Date.parse(prompt.at);
    return p.mission?.autonomous_decisions?.filter(d => Date.parse(d.timestamp) >= start) ?? [];
  });
  const summary = createMemo(() => enabled() && answered() ? current() : undefined);
  return (
    <Show when={settled() && (summary() || decisions().length > 0)}>
      <aside class={`turn-recap verdict-${verdict()}`} aria-label="Turn summary">
        <div class="turn-recap-head"><span class="turn-recap-dot" aria-hidden="true" />{tone[verdict()] ?? verdict()}</div>
        <Show when={decisions().length > 0}>
          <ul aria-label="Autonomous decisions">
            <For each={decisions()}>{decision =>
              <li>{decision.question} <strong>{decision.chosen}</strong> <span class="dim">({decision.reason === "afk" ? "AFK mode" : "timed out"})</span></li>
            }</For>
          </ul>
        </Show>
        <Show when={summary()}>{d => (
          <>
            <Show when={outcome()}>{text => <p>{text()}</p>}</Show>
            <Show when={d().unresolved || d().decision}><p class="dim">{d().decision || d().unresolved}</p></Show>
            <Show when={verdict() !== "failed" && verdict() !== "interrupted" && d().suggestions?.length}>
              <div class="turn-recap-actions"><For each={d().suggestions!.slice(0, 2)}>{(s) => <button type="button" class="s-btn sm" title="Put in the message box" onClick={() => p.onDraft(s)}>{s}</button>}</For></div>
            </Show>
          </>
        )}</Show>
      </aside>
    </Show>
  );
}
