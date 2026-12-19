import { describe, expect, it, vi } from "vitest";
import { render, fireEvent, screen, waitFor } from "@solidjs/testing-library";
import { createSignal } from "solid-js";
import { LocalAccountPicker } from "../src/ClaudePermissionPicker";
import { describeError } from "../src/ErrorNotice";
import { localBinding, rememberBinding } from "../src/localAgents";
import { MissionDock } from "../src/mission/MissionView";
import { MissionGlyph } from "../src/MissionGlyph";
import { missionPhase } from "../src/missionLaunch";
import { withLiveExecution } from "../src/nativeChromeBridge";
import { isSettledStatus, missionActivity, missionPresentation, presentedStatus } from "../src/missionStatus";
import type { LocalAccountSource } from "../src/localAccounts";
import type { Mission } from "../src/api";
import type { ContinuationSummary } from "../src/continuations";

const continuation: ContinuationSummary = { count: 1, items: [{ id: "ldgr-wake", state: "scheduled", trigger: "time", next_at: "2026-11-12T23:30:00Z" }] };
const finished = { job_id: "turn", node_id: "ashur", phase: "finished", node_state: "succeeded", exit_code: 0 };
const base = { id: "ldgr", status: "active", title: "ldgr", history: [] } as Mission;

describe("mission status truth event replay", () => {
  it("does not turn green between turn end, child end and wakeup delivery", () => {
    const [mission, update] = createSignal<Mission>(base);
    const view = render(() => <MissionGlyph status={presentedStatus(mission())} continuation={mission().continuation} />);
    const replay: [Partial<Mission>, string][] = [
      [{ continuation }, "active"],
      [{ status: "completed", remote_job: finished, live_children_count: 1 }, "waiting_background"],
      [{ live_children_count: 0 }, "awaiting_wakeup"],
      [{ status: "awaiting_user", terminal_reason: "awaiting_wakeup" }, "awaiting_wakeup"],
      [{ status: "completed", terminal_reason: "completed" }, "awaiting_wakeup"],
    ];
    for (const [event, expected] of replay) {
      update(m => ({ ...m, ...event }));
      expect(presentedStatus(mission())).toBe(expected);
      expect(isSettledStatus(presentedStatus(mission()))).toBe(false);
      expect(view.container.querySelector(".mission-glyph.success")).toBeNull();
      expect(missionPresentation(mission()).tone).not.toBe("success");
    }
    update(m => ({ ...m, continuation: null }));
    expect(presentedStatus(mission())).toBe("completed");
    expect(view.container.querySelector(".mission-glyph.success")).not.toBeNull();
  });

  it.each([
    { status: "awaiting_user", terminal_reason: "awaiting_wakeup" },
    { status: "completed", execution: { terminal_reason: "awaiting_wakeup" } },
    { status: "completed", continuation: { count: 1, items: [] } },
    { status: "active", continuation, remote_job: finished },
    { status: "completed", terminal_reason: "awaiting_wakeup", remote_job: { ...finished, terminal_reason: "awaiting_wakeup" } },
  ])("keeps pending work when the job end arrives first: %j", facts => {
    const mission = { ...base, ...facts };
    expect(presentedStatus(mission)).toBe("awaiting_wakeup");
    expect(missionActivity(mission).working).toBe(false);
  });

  it("shows the known wake-up time without expiring overdue work on the client", () => {
    const shown = missionPresentation({ ...base, status: "completed", continuation });
    expect(shown.label).toBe(`Wake-up scheduled for ${new Date(continuation.items[0].next_at!).toLocaleString(undefined, { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" })}`);
    expect(shown.tone).toBe("scheduled");
  });

  it("does not animate the parent's startup row for running children", () => {
    const mission = { ...base, status: "completed", live_children_count: 1, remote_job: finished };
    expect(presentedStatus(mission)).toBe("waiting_background");
    expect(missionActivity(mission).working).toBe(false);
    expect(missionPresentation(mission).tone).toBe("running");
    expect(missionPresentation(mission).label).toBe("1 child agent running");
  });

  it("combines active child count and scheduled wake-up calmly without alarmist stopped copy", () => {
    const coordinator = {
      ...base,
      status: "awaiting_user",
      terminal_reason: "remote_node_job",
      live_children_count: 4,
      continuation,
      remote_job: finished,
    };
    const expectedWake = `Wake-up scheduled for ${new Date(continuation.items[0].next_at!).toLocaleString(undefined, { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" })}`;
    expect(presentedStatus(coordinator)).toBe("waiting_background");
    expect(missionPresentation(coordinator).label).toBe(`4 child agents running · ${expectedWake}`);
    const phase = missionPhase(coordinator, true);
    expect(phase.moving).toBe(false);
    expect(phase.failed).toBeUndefined();
    expect(phase.label).toBe(`4 child agents running · ${expectedWake}`);
    expect(phase.detail).not.toContain("stopped");
    expect(phase.detail).toContain("will resume automatically");
  });

  it("distinguishes user input, completion, failure and actual execution", () => {
    expect(missionPresentation({ ...base, status: "awaiting_user" }).tone).toBe("quiet");
    expect(missionPresentation({ ...base, status: "completed" }).tone).toBe("success");
    expect(missionPresentation({ ...base, status: "failed", continuation }).tone).toBe("attention");
    expect(missionPresentation({ ...base, continuation }).tone).toBe("running");
  });

  it("preserves terminal_reason, continuation, and live_children_count across live execution projection", () => {
    const row = { ...base, status: "active" } as Mission;
    const owner = {
      ...base,
      status: "awaiting_user",
      updated_at: "2026-12-15T07:30:00Z",
      terminal_reason: "awaiting_wakeup",
      continuation,
      live_children_count: 4,
    } as Mission;
    const [merged] = withLiveExecution([row], new Map([[base.id, owner]]));
    expect(merged.terminal_reason).toBe("awaiting_wakeup");
    expect(merged.continuation).toEqual(continuation);
    expect(merged.live_children_count).toBe(4);
    expect(presentedStatus(merged)).toBe("waiting_background");
  });

  it("lets an existing local Antigravity conversation switch from Core accounts to Local login", () => {
    const [source, setSource] = createSignal<LocalAccountSource>("core");
    const view = render(() => (
      <LocalAccountPicker
        compact
        harness="antigravity"
        value={source()}
        coreAccount="contact@lfglabs.dev"
        onSelectSource={next => setSource(next)}
      />
    ));
    const trigger = view.getByRole("button", { name: "Accounts: Core accounts" });
    expect(trigger.getAttribute("title")).toContain("contact@lfglabs.dev");
    fireEvent.click(trigger);
    fireEvent.click(screen.getByText("Local login"));
    expect(source()).toBe("local");
    expect(view.getByRole("button", { name: "Accounts: Local login" })).toBeTruthy();
  });

  it("keeps Core accounts clickable inside MissionDock when the mission tab is visible (active=true) and failed", async () => {
    const missionId = "f5eacd6b-36bd-4cb5-8a57-62640f8ab3c7";
    const storedBindings: Record<string, unknown> = {};
    let rev = 100;
    const win = window as unknown as {
      __ORB_DESKTOP__?: {
        core: {
          invoke: (cmd: string, args?: Record<string, unknown>) => Promise<unknown>;
          Channel: new <T>() => { onmessage: (value: T) => void };
        };
      };
    };
    const prevDesktop = win.__ORB_DESKTOP__;
    win.__ORB_DESKTOP__ = {
      core: {
        Channel: class <T> {
          onmessage: (value: T) => void = () => {};
        },
        invoke: async (cmd: string, args?: Record<string, unknown>) => {
          if (cmd === "local_bindings_refresh") {
            return { revision: rev, bindings: { ...storedBindings } };
          }
          if (cmd === "local_binding_set" && args && typeof args.id === "string") {
            rev += 1;
            if (args.binding) storedBindings[args.id] = args.binding;
            else delete storedBindings[args.id];
            return { revision: rev, bindings: { ...storedBindings } };
          }
          if (cmd.endsWith("_subscribe")) return 1;
          return null;
        },
      },
    };
    try {
      await rememberBinding(missionId, {
        harness: "antigravity",
        bin: "/usr/bin/agy",
        cwd: "/tmp/local-ws",
        model: "gemini-4-neon",
        accountSource: "core",
        coreAccount: "contact@lfglabs.dev",
        sessionId: "private-home-sid-42",
      });
      const failedLocalMission = {
        ...base,
        id: missionId,
        status: "failed",
        backend: "antigravity",
        model_override: "gemini-4-neon",
        placement_kind: "client",
        tags: ["placement:client"],
      } as Mission;
      const onClearError = vi.fn();
      const view = render(() => (
        <MissionDock
          mission={failedLocalMission}
          active={true}
          items={[]}
          destination="This computer"
          onClearError={onClearError}
        />
      ));
      const trigger = view.getByRole("button", { name: "Accounts: Core accounts" }) as HTMLButtonElement;
      expect(trigger.disabled).toBe(false);
      expect(trigger.querySelector(".model-label")?.textContent).toBe("Core accounts");
      expect(view.getByRole("button", { name: "Change machine" }).querySelector(".under-label")?.textContent).toBe("This computer");
      expect(view.getByRole("button", { name: "Transfer to another agent" }).querySelector(".under-label")).toBeTruthy();
      fireEvent.click(trigger);
      fireEvent.click(screen.getByText("Local login"));
      await waitFor(() => {
        expect(localBinding(missionId)?.accountSource).toBeUndefined();
        expect(localBinding(missionId)?.coreAccount).toBeUndefined();
        expect(localBinding(missionId)?.sessionId).toBeUndefined();
        expect(onClearError).toHaveBeenCalledTimes(1);
        expect(view.getByRole("button", { name: "Accounts: Local login" })).toBeTruthy();
      });
    } finally {
      if (prevDesktop) win.__ORB_DESKTOP__ = prevDesktop;
      else delete win.__ORB_DESKTOP__;
    }
  });

  it("surfaces tagged [orb:provider_unavailable] VPN relay timeouts and long Core accounts refusals plainly", () => {
    const relayUnreachable = describeError(
      "Core accounts: cannot reach Orb Core's account VPN relay (10.88.0.1:8318) from this computer. Check your Lean-Mesh connection (wg-leanmesh0) or switch this conversation to Local login.",
      "Mission failed",
      "antigravity",
    );
    expect(relayUnreachable.title).toBe("Can’t reach Orb Core’s account VPN relay");
    expect(relayUnreachable.message).toContain("Local login");

    const vpnTimeout = describeError(
      "[orb:provider_unavailable] Antigravity sign-in timed out while contacting Google (a VPN-routed account needs the node to reach the Core relay). Check its connection in Inference if retries keep failing.",
      "Mission failed",
      "antigravity",
    );
    expect(vpnTimeout.title).toBe("Antigravity sign-in timed out");
    expect(vpnTimeout.message).toContain("Local login");
    expect(vpnTimeout.message).not.toContain("See details for the backend response");

    const allExhausted = describeError(
      "Core accounts: All 5 VPN-routed Antigravity account(s) Orb Core can lend are out of quota, waiting for Google verification, or signed out (2 other account(s) are on Direct mode without a VPN route and cannot be lent to local computers). Attach a VPN to another account in Inference, verify/wait for a quota reset, or use Local login.",
      "Mission failed",
      "antigravity",
    );
    expect(allExhausted.title).toBe("Core accounts unavailable");
    expect(allExhausted.message).toContain("All 5 VPN-routed Antigravity account(s)");
    expect(allExhausted.message).not.toContain("See details for the backend response");
  });
});
