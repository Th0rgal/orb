import { createSignal } from "solid-js";
import { fireEvent, render, screen, waitFor } from "@solidjs/testing-library";
import { afterEach, expect, it, vi } from "vitest";
import * as api from "../src/api";
import { GooglePlanRecovery } from "../src/GooglePlanRecovery";
import { googlePlanPool, parseGooglePlanOverview, refreshGooglePlan, setGooglePlanOverview } from "../src/googleAiPlan";
import { applyStreamEvent } from "../src/transcriptModel";
import { storedToStream, type StoredEvent } from "../src/stream";
import { describeError, isGooglePlanSignInFailure } from "../src/ErrorNotice";
import { MissionFailure } from "../src/missionLaunch";

const providers = Array.from({ length: 7 }, (_, i) => ({
  provider_type: "antigravity", id: String(i+1), enabled: true, account_email: `user${i+1}@example.test`,
})) as api.AIProvider[];
const state = () => parseGooglePlanOverview({ accounts: providers.map(p => ({
  account_id: p.id, manage: p.id !== "5", logins: ["1","2","5","7"].includes(p.id)
    ? [{ harness: "opencode", status: "reconnect" }, { harness: "pi", status: "ok" }] : [],
})) });
const expired = "Your Google AI Ultra plan sign-in expired. Run /connect to sign in with Google again.";
afterEach(() => {
  vi.restoreAllMocks();
  setGooglePlanOverview(parseGooglePlanOverview({ accounts: [] }));
});

it("replays metadata-only client failure and preserves a more specific pool summary", () => {
  const metadata = { status:"failed", error:expired, answer_source:"client" };
  const failed = { type: "mission_status_changed", data:{ status:"failed", metadata } };
  const stored = storedToStream({ event_type: failed.type, metadata } as StoredEvent)!;
  const summary = "Core accounts: Google AI Ultra plan unavailable for OpenCode. All 4 configured accounts need to sign in again. Reconnect in Inference.";
  for (const event of [failed, stored]) {
    expect(applyStreamEvent([], event)).toMatchObject([{kind:"error",text:expired,terminal:true}]);
  }
  expect(applyStreamEvent([], {...failed,data:{...failed.data,summary}})).toMatchObject([{text:summary}]);
  expect(isGooglePlanSignInFailure(summary)).toBe(true);
  expect(describeError(expired).title).toBe("Google AI Ultra needs attention");
});

it("counts enabled sign-ins per harness and respects Core's availability", () => {
  const plans = state();
  expect(googlePlanPool(providers, "opencode", plans)).toMatchObject({total:4,available:0});
  expect(googlePlanPool(providers,"pi",plans)).toMatchObject({total:4,available:4});
  plans.accounts[0].logins[1].in_use = true;
  plans.accounts[1].logins[1].available = false;
  const rows = providers.map(a => ({...a, effective_enabled: a.id !== "5"}));
  expect(googlePlanPool(rows,"pi",plans)).toMatchObject({total:3,available:1});
});

it("shows only manageable sign-ins, keeps resume after reconnect and offers other choices", async () => {
  const current = state();
  vi.spyOn(api,"api").mockResolvedValue(current);
  vi.spyOn(api,"listProviders").mockResolvedValue(providers);
  const onSwitch = vi.fn(), onChangeModel = vi.fn(), onResume = vi.fn();
  const ui = render(() => <MissionFailure error={expired} onResume={onResume}
    recoveryActions={() => <GooglePlanRecovery harness="opencode" onSwitch={onSwitch} onChangeModel={onChangeModel}/>} />);
  await ui.findByText("user2@example.test · Reconnect");
  expect(ui.queryByText(/user5@example/)).toBeNull();
  fireEvent.click(ui.getByText("Switch to Pi…"));
  fireEvent.click(ui.getByText("Change model…"));
  expect(onSwitch).toHaveBeenCalledOnce();
  expect(onChangeModel).toHaveBeenCalledOnce();
  current.accounts[1].logins[0].status = "ok";
  await refreshGooglePlan(true);
  await waitFor(() => expect(ui.getByRole("status").textContent).toContain("1 of 4"));
  expect(ui.queryByText("user2@example.test · Reconnect")).toBeNull();
  fireEvent.click(ui.getByText("Resume"));
  expect(onResume).toHaveBeenCalledOnce();
});

it("keeps a pending reconnect across mission snapshots until the failure changes", async () => {
  const [mission, setMission] = createSignal({ id: "m", backend: "opencode", status: "failed", status_message: expired } as api.Mission);
  vi.spyOn(api, "listProviders").mockResolvedValue(providers);
  vi.spyOn(api, "api").mockResolvedValue(state());
  const ui = render(() => <MissionFailure mission={mission()}
    recoveryActions={text => text === expired && <GooglePlanRecovery harness="opencode" />} />);
  const button = await ui.findByText("user2@example.test · Reconnect");
  vi.mocked(api.api).mockReturnValueOnce(new Promise<never>(() => {}));
  fireEvent.click(button);
  const starting = await screen.findByText("Starting the account login…");
  setMission(previous => ({ ...previous }));
  expect(starting.isConnected).toBe(true);
  setMission(previous => ({ ...previous, status_message: "Other error" }));
  expect(starting.isConnected).toBe(false);
});
