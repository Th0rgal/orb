import { expect, it } from "vitest";
import { render } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { Transcript } from "../src/Transcript";
import { isFleetNodeOnline, recordFleet } from "../src/machineLoad";
import { applyStreamEvent, applyStreamEvents, buildTranscript, visibleTranscript } from "../src/transcriptModel";
import { storedToStream, type StreamEvent } from "../src/stream";

const cancelled = (sequence: number) => storedToStream({
  id: sequence, sequence, event_id: `cancel-${sequence}`, event_type: "assistant_message",
  timestamp: "", content: "Cancelled", metadata: { success: false, resumable: true },
})!;
const resume = (id: string, queued = false): StreamEvent => ({
  type: "user_message", data: { id, content: "You were interrupted, resume your work.", queued },
});

it("replays repeated cancellations with only the current attempt's notice visible", () => {
  const events = [cancelled(49), resume("first"), cancelled(76)];
  const items = buildTranscript(events);
  const { container } = render(() => <Transcript items={items} />);
  expect(container.textContent?.match(/Mission cancelled/g)).toHaveLength(1);
  expect(container.textContent).not.toContain("Mission failed");
  expect(items.filter(item => item.kind === "error")).toHaveLength(2);

  const resumed = applyStreamEvent(items, resume("second"));
  expect(visibleTranscript(resumed).filter(item => item.kind === "error")).toHaveLength(0);
  expect(resumed).toEqual(buildTranscript([...events, resume("second")]));
});

it("shows one card when Core stops a silent turn", () => {
  const stored = (sequence: number, event_type: string, content: string) =>
    storedToStream({ id: sequence, sequence, event_id: null, event_type, timestamp: "", content, metadata: event_type === "error" ? {} : { status: "interrupted" } } as never)!;
  const items = buildTranscript([
    { type: "user_message", data: { id: "goal", content: "Build it" } },
    stored(2, "error", "The running turn produced no output for 60 min and was stopped. Resume to continue."),
    stored(3, "mission_status_changed", '{"status":"interrupted","terminal_reason":"hung_run"}'),
  ]);
  expect(items.filter(item => item.kind === "error")).toMatchObject([{ terminal: true, text: expect.stringContaining("no output for 60 min") }]);
});

it("dismisses the notice live only when a queued follow-up is delivered", () => {
  const [items, setItems] = createSignal(buildTranscript([cancelled(49)]));
  const { container } = render(() => <Transcript items={items()} />);
  setItems(items => applyStreamEvent(items, resume("retry", true)));
  expect(container.textContent).toContain("Mission cancelled");
  setItems(items => applyStreamEvent(items, resume("retry")));
  expect(container.textContent).not.toContain("Mission cancelled");
});

it("preserves diagnostic errors and labels actual failures correctly", () => {
  const items = buildTranscript([
    { type: "error", data: { message: "Transport unavailable" } },
    resume("retry"),
    { type: "assistant_message", data: { success: false, content: "Build failed" } },
  ]);
  const { container } = render(() => <Transcript items={items} />);
  expect(container.textContent).toContain("Transport unavailable");
  expect(container.textContent).toContain("Mission failed");
  expect(container.textContent).toContain("Build failed");
});

it("renders a local failure below the prompt using the red notice, without a yellow banner", async () => {
  const { LaunchStatus, MissionFailure } = await import("../src/missionLaunch");
  const mission = {status:"failed",terminal_reason:"client_runner"} as import("../src/api").Mission;
  const {container}=render(()=><><LaunchStatus destination="This computer" mission={mission}/><Transcript items={[{kind:"user",key:"u",text:"My prompt"}]}/><MissionFailure mission={mission} error="The local transport was rejected"/></>);
  expect(container.querySelector('.launch-status')).toBeNull();
  const error=container.querySelector('.error-notice')!;
  expect(error.textContent).toContain('The local transport was rejected');
  expect(container.querySelector('.user')!.compareDocumentPosition(error)&Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
});
it("does not duplicate a failure already in the transcript and renders Resume inside the transcript error card",async()=>{
 const {MissionFailure}=await import("../src/missionLaunch");
 let resumed = 0;
 const {container}=render(()=><><Transcript items={[{kind:"user",key:"u",text:"My prompt"},{kind:"error",key:"e",text:"CLI error: Antigravity ended without a SUCCESS result; resume this conversation before retrying work"}]} onResume={()=>{resumed++;}}/><MissionFailure mission={{status:"failed"} as import("../src/api").Mission} failureInTranscript onResume={()=>{resumed++;}}/></>);
 const cards=container.querySelectorAll('.error-notice');
 expect(cards).toHaveLength(1);
 const btn=cards[0].querySelector('.error-notice-actions .error-notice-link') as HTMLButtonElement | null;
 expect(btn?.textContent).toBe('Resume');
 btn?.click();
 expect(resumed).toBe(1);
});

it("surfaces stored mission_status_changed failure summaries instead of generic remote dispatch failed", async () => {
  const { MissionFailure } = await import("../src/missionLaunch");
  const events = [
    storedToStream({
      id: 1, sequence: 1, event_id: "u-1", event_type: "user_message",
      timestamp: "", content: "Large prompt", metadata: {},
    })!,
    storedToStream({
      id: 2, sequence: 2, event_id: "s-2", event_type: "mission_status_changed",
      timestamp: "", content: "Antigravity prompts must be at most 16 KiB; put large context in workspace files",
      metadata: { status: "failed", summary: "Antigravity prompts must be at most 16 KiB; put large context in workspace files" },
    })!,
    storedToStream({
      id: 3, sequence: 3, event_id: "s-3", event_type: "mission_status_changed",
      timestamp: "", content: "",
      metadata: { status: "failed", summary: null },
    })!,
  ];
  const items = buildTranscript(events);
  const visible = visibleTranscript(items);
  const failureInTranscript = visible.some(item => item.kind === "error" && !item.resumable && !item.diagnostic);
  expect(failureInTranscript).toBe(true);
  const mission = { status: "failed", terminal_reason: "remote_dispatch_failed" } as import("../src/api").Mission;
  const { container } = render(() => (
    <>
      <Transcript items={items} />
      <MissionFailure mission={mission} failureInTranscript={failureInTranscript} />
    </>
  ));
  const cards = container.querySelectorAll(".error-notice");
  expect(cards).toHaveLength(1);
  expect(cards[0].textContent).toContain("Antigravity prompt exceeds 16 KiB");
  expect(cards[0].textContent).toContain("Antigravity prompts must be at most 16 KiB; put large context in workspace files");
  expect(cards[0].textContent).not.toContain("remote dispatch failed");
});


it("shows one Daybreak hardware-key card instead of turning failed-turn assistant prose into a second Mission failed card", () => {
  const daybreakMsg = "You’re approved for Daybreak Blue, but this response cannot be shown as this session was not authenticated with one of your authorized hardware keys. Please re-authenticate with your hardware key and try your request again.";
  const longProse = "Completed all 353 checks across the repository and prepared the final report. ".repeat(6);
  const events = [
    storedToStream({ id: 1, sequence: 1, event_id: "u-1", event_type: "user_message", timestamp: "", content: "/goal audit", metadata: {} })!,
    storedToStream({ id: 2, sequence: 2, event_id: "e-2", event_type: "error", timestamp: "", content: daybreakMsg, metadata: {} })!,
    storedToStream({ id: 3, sequence: 3, event_id: "s-3", event_type: "mission_status_changed", timestamp: "", content: longProse, metadata: { status: "failed", reason: "remote_job_failed", answer_outcome: "failed" } })!,
  ];
  const items = buildTranscript(events);
  const errors = visibleTranscript(items).filter(item => item.kind === "error");
  expect(errors).toHaveLength(1);
  expect(errors[0].kind === "error" && errors[0].text).toBe(daybreakMsg);
  const { container } = render(() => <Transcript items={items} />);
  const cards = container.querySelectorAll(".error-notice");
  expect(cards).toHaveLength(1);
  expect(cards[0].textContent).toContain("Daybreak Blue requires hardware key sign-in");
  expect(cards[0].textContent).not.toContain("The request could not be completed");
});

it("deduplicates curly vs escaped Daybreak errors without overwriting the clean message with a technical wrapper", () => {
  const clean = "You’re approved for Daybreak Blue, but this response cannot be shown as this session was not authenticated with one of your authorized hardware keys. Please re-authenticate with your hardware key and try your request again.";
  const wrapped = `{"type":"turn.failed","error":{"message":"You\\u2019re approved for Daybreak Blue, but this response cannot be shown as this session was not authenticated with one of your authorized hardware keys. Please re-authenticate with your hardware key and try your request again."}}`;
  const items = buildTranscript([
    { type: "user_message", data: { id: "u-1", content: "Run check" } },
    { type: "error", data: { message: clean } },
    { type: "error", data: { message: wrapped } },
  ]);
  const errors = visibleTranscript(items).filter(item => item.kind === "error");
  expect(errors).toHaveLength(1);
  expect(errors[0].kind === "error" && errors[0].text).toBe(clean);
});

it("shows one card when a harness failure is followed by the node's generic status summary", () => {
  const events = [
    storedToStream({ id: 1, sequence: 1, event_id: "u-1", event_type: "user_message", timestamp: "", content: "Go", metadata: {} })!,
    storedToStream({ id: 2, sequence: 2, event_id: "a-2", event_type: "assistant_message", timestamp: "", content: "Remote codex job failed: Argument list too long (os error 7).", metadata: { success: false } })!,
    storedToStream({ id: 3, sequence: 3, event_id: "s-3", event_type: "mission_status_changed", timestamp: "", content: "Remote node 'ashur' finished", metadata: { status: "failed", summary: "Remote node 'ashur' finished" } })!,
  ];
  const errors = buildTranscript(events).filter(item => item.kind === "error");
  expect(errors).toHaveLength(1);
  expect(errors[0].kind === "error" && errors[0].text).toContain("Argument list too long");
});

it("turns a silent remote end_turn without assistant text into an actionable warning card with Resume", () => {
  const events = [
    storedToStream({ id: 1, sequence: 1, event_id: "u-1", event_type: "user_message", timestamp: "", content: "Summarize findings", metadata: {} })!,
    storedToStream({ id: 2, sequence: 2, event_id: "t-2", event_type: "thinking", timestamp: "", content: "Let me write the final summary.", metadata: { done: true } })!,
    storedToStream({
      id: 3, sequence: 3, event_id: "a-3", event_type: "assistant_message", timestamp: "",
      content: "Remote opencode job 9c834349-1203-486c-8abf-977a118763b9 on node 'managed-mmdb9nz2ms' finished without assistant text (stop reason: end_turn).",
      metadata: { success: true },
    })!,
  ];
  const items = buildTranscript(events);
  let resumed = 0;
  const { container } = render(() => <Transcript backend="opencode" items={items} onResume={() => { resumed++; }} />);
  const card = container.querySelector(".error-notice.warning")!;
  expect(card).not.toBeNull();
  expect(card.textContent).toContain("OpenCode stopped without a written reply");
  expect(card.textContent).toContain("managed-mmdb9nz2ms");
  const btn = card.querySelector(".error-notice-actions .error-notice-link") as HTMLButtonElement | null;
  expect(btn?.textContent).toBe("Resume");
  btn?.click();
  expect(resumed).toBe(1);
});

it("deduplicates repeated hung-node warnings and hides them once the turn resumes progress", () => {
  const warningText = "Node `ashur` answers ping but its API is unresponsive.";
  const repeated = buildTranscript([
    storedToStream({ id: 1, sequence: 1, event_id: "u-1", event_type: "user_message", timestamp: "", content: "Run check", metadata: {} })!,
    storedToStream({ id: 2, sequence: 2, event_id: "e-2", event_type: "error", timestamp: "", content: warningText, metadata: {} })!,
    storedToStream({ id: 3, sequence: 3, event_id: "e-3", event_type: "error", timestamp: "", content: warningText, metadata: {} })!,
  ]);
  const { container: whileWaiting } = render(() => <Transcript items={visibleTranscript(repeated)} />);
  const cards = whileWaiting.querySelectorAll(".error-notice.warning");
  expect(cards).toHaveLength(1);
  expect(cards[0].querySelector("code")?.textContent).toBe("ashur");

  const recovered = applyStreamEvent(repeated, storedToStream({
    id: 4, sequence: 4, event_id: "a-4", event_type: "assistant_message", timestamp: "",
    content: "The node answered and the check passed.", metadata: { success: true },
  })!);
  const { container: afterRecovery } = render(() => <Transcript items={visibleTranscript(recovered)} />);
  expect(afterRecovery.querySelectorAll(".error-notice")).toHaveLength(0);
  expect(afterRecovery.textContent).toContain("The node answered and the check passed.");
});

it("collapses similar or wrapped error notices within the same turn into a single card", () => {
  const sameTurnWrapped = buildTranscript([
    storedToStream({ id: 1, sequence: 1, event_id: "u-1", event_type: "user_message", timestamp: "", content: "Resume check", metadata: {} })!,
    storedToStream({ id: 2, sequence: 2, event_id: "e-2", event_type: "error", timestamp: "", content: "Node `ashur` answers ping but its API is unresponsive.", metadata: {} })!,
    storedToStream({ id: 3, sequence: 3, event_id: "tc-3", event_type: "tool_call", timestamp: "", content: "", tool_call_id: "sched-1", tool_name: "schedule", metadata: { done: false } })!,
    storedToStream({ id: 4, sequence: 4, event_id: "e-4", event_type: "error", timestamp: "", content: "Wakeup dispatch failed: Node 'ashur' answers ping but its API is unresponsive", metadata: {} })!,
  ]);
  const { container: c1 } = render(() => <Transcript items={visibleTranscript(sameTurnWrapped)} />);
  expect(c1.querySelectorAll(".error-notice")).toHaveLength(1);

  const errorThenPrefixedStatus = buildTranscript([
    storedToStream({ id: 10, sequence: 10, event_id: "u-10", event_type: "user_message", timestamp: "", content: "Deploy", metadata: {} })!,
    storedToStream({ id: 11, sequence: 11, event_id: "e-11", event_type: "error", timestamp: "", content: "Rate limit exceeded for model gemini-4-neon", metadata: {} })!,
    storedToStream({
      id: 12, sequence: 12, event_id: "s-12", event_type: "mission_status_changed", timestamp: "",
      content: "Mission failed: Rate limit exceeded for model gemini-4-neon",
      metadata: { status: "failed", summary: "Mission failed: Rate limit exceeded for model gemini-4-neon" },
    })!,
  ]);
  const { container: c2 } = render(() => <Transcript items={visibleTranscript(errorThenPrefixedStatus)} />);
  expect(c2.querySelectorAll(".error-notice")).toHaveLength(1);
});

it("dismisses hung-node warnings on in-place tool_result/text_delta progress or fleet node recovery", () => {
  const warningText = "Node `ashur` answers ping but its API is unresponsive.";
  try {
    recordFleet([]);
    // Exact sequence from mission d186dca1: cumulative text_delta_latest + running schedule tool_call
    // precede the hung-node error, then tool_result + cumulative text_delta update earlier items in place.
    const parked = buildTranscript([
      storedToStream({ id: 554, sequence: 554, event_id: "td-554", event_type: "text_delta", timestamp: "", content: "Initial check complete.", metadata: {} })!,
      storedToStream({ id: 567, sequence: 567, event_id: "tc-567", event_type: "tool_call", timestamp: "", content: "", tool_call_id: "sched-1", tool_name: "schedule", metadata: { done: false } })!,
      storedToStream({ id: 568, sequence: 568, event_id: "e-568", event_type: "error", timestamp: "", content: warningText, metadata: {} })!,
    ]);
    expect(visibleTranscript(parked, isFleetNodeOnline).filter(i => i.kind === "error")).toHaveLength(1);

    const afterInPlaceProgress = applyStreamEvents(parked, [
      storedToStream({ id: 569, sequence: 569, event_id: "tr-569", event_type: "tool_result", timestamp: "", content: "Timer fired", tool_call_id: "sched-1", tool_name: "schedule", metadata: { done: true } })!,
      storedToStream({ id: 570, sequence: 570, event_id: "td-570", event_type: "text_delta", timestamp: "", content: "Initial check complete.\n\nNext check passed.", metadata: {} })!,
    ]);
    expect(visibleTranscript(afterInPlaceProgress, isFleetNodeOnline).filter(i => i.kind === "error")).toHaveLength(0);

    // Next long schedule tool starts (582), node briefly hangs (583), then node recovers online in fleet while schedule stays parked.
    const nextParkedWithHang = applyStreamEvents(afterInPlaceProgress, [
      storedToStream({ id: 582, sequence: 582, event_id: "tc-582", event_type: "tool_call", timestamp: "", content: "", tool_call_id: "sched-2", tool_name: "schedule", metadata: { done: false } })!,
      storedToStream({ id: 583, sequence: 583, event_id: "e-583", event_type: "error", timestamp: "", content: warningText, metadata: {} })!,
    ]);
    const { container } = render(() => <Transcript items={nextParkedWithHang} />);
    expect(container.querySelectorAll(".error-notice.warning")).toHaveLength(1);

    recordFleet([{ id: "ashur", status: "online" } as never]);
    expect(container.querySelectorAll(".error-notice")).toHaveLength(0);
    expect(visibleTranscript(nextParkedWithHang, isFleetNodeOnline).filter(i => i.kind === "error")).toHaveLength(0);
  } finally {
    recordFleet([]);
  }
});
