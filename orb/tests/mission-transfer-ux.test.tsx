import { cleanup, fireEvent, render, screen } from "@solidjs/testing-library";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { Mission } from "../src/api";
import { classifyProcessLaunchFailure, describeError, isNonResumableError } from "../src/ErrorNotice";
import { MissionFailure } from "../src/missionLaunch";
import { executionPhaseLabel } from "../src/missionStatus";
import { storedToStream } from "../src/stream";
import { Transcript } from "../src/Transcript";
import { buildTranscript, visibleTranscript, type StreamItem } from "../src/transcriptModel";
import { TurnRecap } from "../src/TurnRecap";
import * as inboxDigest from "../src/inboxDigest";

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

const OPENCODE_E2BIG =
  "/srv/sandboxed-storage/workspaces/mission-86d91cc3/.sandboxed-sh-opencode-cmd.sh: 2: opencode: Argument list too long";

describe("process-launch failure classification & recovery", () => {
  it("keeps provider authentication failures actionable without guessing the account", () => {
    const raw = "Authentication required: provider authentication required";
    const resume = vi.fn();
    render(() => <Transcript items={[{ kind: "error", key: "auth", text: raw }]} backend="opencode" onResume={resume} />);
    expect(screen.getByText("Provider sign-in required")).toBeTruthy();
    expect(screen.getByText(raw)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Resume" }));
    expect(resume).toHaveBeenCalledOnce();
  });

  it("labels OpenCode E2BIG distinctly from model errors and explains backend update vs direct continuation", () => {
    const info = classifyProcessLaunchFailure(OPENCODE_E2BIG, "opencode");
    expect(info).toMatchObject({
      kind: "arg_list_too_long",
      nonResumable: true,
      title: "OpenCode could not start",
    });
    expect(info?.message).toContain("exceeded the system command-line limit");
    expect(info?.message).toContain("Update the backend");
    expect(info?.message).toContain("without transferring again");
    expect(info?.message).toContain("original conversation");
    expect(isNonResumableError(OPENCODE_E2BIG, "opencode")).toBe(true);
  });

  it("classifies missing binaries and spawn permission failures per harness without affecting inference errors", () => {
    expect(describeError("zsh: command not found: claude", "Mission failed", "claudecode")).toMatchObject({
      title: "Claude Code could not start",
      nonResumable: true,
    });
    expect(describeError("Failed to start Codex CLI: Permission denied (os error 13)", "Mission failed", "codex")).toMatchObject({
      title: "Codex could not start",
      nonResumable: true,
    });
    expect(describeError("Model error", "Mission failed", "opencode").message).not.toContain("Model error");
    expect(isNonResumableError("Our servers are experiencing high traffic right now", "opencode")).toBe(false);
  });
});

describe("single failure card invariant across event orderings", () => {
  const userEv = storedToStream({
    id: 1,
    sequence: 1,
    event_id: "u-1",
    event_type: "user_message",
    timestamp: "",
    content: "Continue transferred conversation",
    metadata: {},
  })!;
  const statusFailedEv = storedToStream({
    id: 2,
    sequence: 2,
    event_id: "s-2",
    event_type: "mission_status_changed",
    timestamp: "",
    content: "Model error",
    metadata: { status: "failed", summary: "Model error" },
  })!;
  const assistantFailedEv = storedToStream({
    id: 3,
    sequence: 3,
    event_id: "a-3",
    event_type: "assistant_message",
    timestamp: "",
    content: OPENCODE_E2BIG,
    metadata: { success: false },
  })!;
  const stderrEv = { type: "error" as const, data: { message: "opencode: Argument list too long" } };

  it.each([
    ["status_then_assistant", [userEv, statusFailedEv, assistantFailedEv]],
    ["assistant_then_status", [userEv, assistantFailedEv, statusFailedEv]],
    ["stderr_then_status_then_assistant", [userEv, stderrEv, statusFailedEv, assistantFailedEv]],
  ])("renders exactly one actionable launch-failure card for %s", (_name, events) => {
    const items = buildTranscript(events);
    const errors = visibleTranscript(items).filter(i => i.kind === "error");
    expect(errors).toHaveLength(1);
    expect(errors[0].kind === "error" && errors[0].text).toBe(OPENCODE_E2BIG);

    const openSource = vi.fn();
    const resume = vi.fn();
    const failedMission: Mission = {
      id: "d65744b9",
      title: "Transferred",
      backend: "opencode",
      model_override: "builtin/smart",
      status: "failed",
      status_message: "Model error",
      tags: ["fork-of:86d91cc3"],
      history: [],
      created_at: "",
      updated_at: "2026-10-29T00:00:00Z",
    };

    const { container } = render(() => (
      <>
        <Transcript
          backend={failedMission.backend}
          items={items}
          onResume={resume}
          onOpenSource={openSource}
        />
        <MissionFailure
          mission={failedMission}
          onResume={resume}
          onOpenSource={openSource}
          failureInTranscript={visibleTranscript(items).some(i => i.kind === "error")}
        />
      </>
    ));

    const cards = container.querySelectorAll(".error-notice");
    expect(cards).toHaveLength(1);
    expect(cards[0].textContent).toContain("OpenCode could not start");
    expect(cards[0].textContent).not.toContain("Model error");
    expect(screen.queryByRole("button", { name: "Resume" })).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "Open original conversation" }));
    expect(openSource).toHaveBeenCalledOnce();
    expect(resume).not.toHaveBeenCalled();
  });
});

describe("unified executionPhaseLabel & TurnRecap", () => {
  it("reports Starting <Harness> until startup is confirmed, then Working", () => {
    const transferred: Mission = {
      id: "d65744b9",
      title: "Transferred",
      backend: "opencode",
      status: "active",
      tags: ["fork-of:86d91cc3"],
      history: [],
      created_at: "",
      updated_at: "",
    };
    expect(executionPhaseLabel(transferred, { activity: false, transferStarting: true })).toBe("Starting OpenCode");
    expect(executionPhaseLabel(transferred, { activity: false })).toBe("Starting OpenCode");
    expect(executionPhaseLabel(transferred, { activity: true })).toBe("Working");
    expect(
      executionPhaseLabel(
        { ...transferred, remote_job: { node_state: "running" } } as Mission,
        { activity: false, transferStarting: false },
      ),
    ).toBe("Working");
    expect(
      executionPhaseLabel(
        { ...transferred, remote_job: { node_state: "queued" } } as Mission,
        { activity: false },
      ),
    ).toBe("Waiting for a free slot");
  });

  it("shows the Uruk launch from submission through the first Antigravity tool call", () => {
    const pending = { id: "uruk-launch", status: "pending", backend: "antigravity" };
    const accepted = { ...pending, status: "active", tags: ["remote-node:uruk"] };
    expect(executionPhaseLabel(null, { remoteLaunch: true })).toBe("Preparing launch");
    expect(executionPhaseLabel(pending, { remoteLaunch: true })).toBe("Preparing launch");
    expect(executionPhaseLabel(accepted, { remoteLaunch: true })).toBe("Waiting for Antigravity output");
    expect(executionPhaseLabel(accepted, { remoteLaunch: true, activity: true })).toBe("Working");
  });

  it("removes the terminal protocol marker from a flattened cached Goal recap", () => {
    const stamp = "2026-10-29T02:00:00Z";
    const raw = "11 + 8 = 19.\n\n19\n<!-- GOAL_COMPLETE -->";
    vi.spyOn(inboxDigest, "getCachedInboxDigest").mockReturnValue({
      updatedMs: Date.parse(stamp), verdict: "succeeded", outcome: raw.replace(/\s+/g, " "), task: "sum",
    });
    const mission: Mission = { id: "goal-recap", title: "Sum", status: "completed", history: [], created_at: stamp, updated_at: stamp };
    const items: StreamItem[] = [{ kind: "text", key: "final", live: false, text: "11 + 8 = 19.\n\n19", goalMarkedText: raw }];
    const rendered = render(() => <TurnRecap mission={mission} items={items} busy={false} onDraft={() => {}} />);
    expect(rendered.container.querySelector(".turn-recap p")?.textContent).toBe("11 + 8 = 19. 19");
    rendered.unmount();
  });

  it("keeps the waiting decision and independent outcomes without reprinting a rendered diagram", () => {
    const stamp = "2026-10-29T02:00:00Z";
    const mission: Mission = { id: "diagram", title: "Deployment", status: "awaiting_user", history: [], created_at: stamp, updated_at: stamp };
    const decision = "Choose which branch to deploy.";
    const full = "### Deployment flow\n\n```mermaid\nflowchart LR\n    A[Draft] --> B{Review}\n```";
    const long = "📦 " + "Introduction text. ".repeat(18) + "Deployment flow\n" + full + "\nSecond path\n```mermaid\nflowchart TD\nA-->B\n```";
    const fallback = (text: string) => [...text.split("\n").map(line => line.trim()).filter(Boolean).join(" ")].slice(0, 400).join("").trimEnd();
    const quoted = "```txt\nThe marker is ```mermaid, for example.\n```";
    const ordinary = "Deployment finished. Please review the output.";
    for (const [reply, outcome, hidden] of [
      [full, fallback(full), true], [full + "\n" + full, fallback(full + "\n" + full), true],
      [long, fallback(long), true],
      [long, "Both paths are ready for review.", false], [quoted, fallback(quoted), false],
      [ordinary, ordinary, false],
    ] as const) {
      vi.spyOn(inboxDigest, "getCachedInboxDigest").mockReturnValue({
        updatedMs: Date.parse(stamp), verdict: "waiting", outcome, task: "deploy", decision,
      });
      const items: StreamItem[] = [{ kind: "text", key: "final", live: false, text: reply }];
      const view = render(() => <TurnRecap mission={mission} items={items} busy={false} onDraft={() => {}} />);
      const recap = view.getByLabelText("Turn summary");
      expect(recap.textContent).toContain("Waiting");
      expect(recap.textContent).toContain(decision);
      expect(recap.querySelector("p:not(.dim)")?.textContent).toBe(hidden ? undefined : outcome);
      view.unmount();
    }
  });

  it("never renders WAITING or follow-up suggestion chips on a failed launch or failed turn", () => {
    const updatedAt = "2026-10-29T02:00:00Z";
    const updatedMs = Date.parse(updatedAt);
    vi.spyOn(inboxDigest, "getCachedInboxDigest").mockReturnValue({
      missionId: "d65744b9",
      updatedMs,
      schemaVersion: 7,
      verdict: "waiting",
      outcome: "Cached v7 summary",
      suggestions: ["Run test suite", "Deploy now"],
    } as ReturnType<typeof inboxDigest.getCachedInboxDigest>);

    const failedMission: Mission = {
      id: "d65744b9",
      title: "Transferred",
      backend: "opencode",
      status: "failed",
      history: [],
      created_at: updatedAt,
      updated_at: updatedAt,
    };

    // Error-only turn (launch failure): TurnRecap does not render at all.
    const launchFailItems: StreamItem[] = [
      { kind: "user", key: "u", text: "Prompt" },
      { kind: "error", key: "e", text: OPENCODE_E2BIG, terminal: true },
    ];
    const first = render(() => <TurnRecap mission={failedMission} items={launchFailItems} busy={false} onDraft={() => {}} />);
    expect(first.container.querySelector(".turn-recap")).toBeNull();
    first.unmount();

    // Turn with partial prose that ended in failure: header says Failed, never Waiting, and hides suggestion chips.
    const partialFailItems: StreamItem[] = [
      { kind: "user", key: "u", text: "Prompt" },
      { kind: "text", key: "t", text: "Started checking...", live: false },
      { kind: "error", key: "e", text: "Network timeout", terminal: true },
    ];
    const second = render(() => <TurnRecap mission={failedMission} items={partialFailItems} busy={false} onDraft={() => {}} />);
    expect(second.container.querySelector(".turn-recap-head")?.textContent).toBe("Failed");
    expect(second.container.textContent).not.toContain("Waiting");
    expect(second.container.querySelectorAll(".turn-recap-actions button")).toHaveLength(0);
    second.unmount();
  });
});
