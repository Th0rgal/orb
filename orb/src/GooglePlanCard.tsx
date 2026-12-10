import { For, Show, onMount } from "solid-js";
import { SettingsCard, SettingsRow } from "./SettingsCard";
import { copyText } from "./clipboard";
import { nativeInvoke } from "./native";
import { GOOGLE_PLAN_NOTICE, googlePlanRows, googlePlanStatusLabel, refreshGooglePlan } from "./googleAiPlan";
import { pathOverrides } from "./localAgents";

const NAMES = { opencode: "OpenCode", pi: "Pi" } as const;

/**
 * This computer's Google AI Ultra plan allowance in OpenCode and Pi (Google's third-party pilot).
 * Each harness signs in itself; Orb shows what the harness reports and how to sign in again.
 */
export function GooglePlanCard() {
  onMount(() => { void refreshGooglePlan(pathOverrides()); });
  return (
    <Show when={nativeInvoke() && googlePlanRows().some(row => row.installed)}>
      <SettingsCard
        title="Google AI Ultra plan · this computer"
        hint={<>A monthly allowance separate from Gemini and Antigravity limits, for personal Ultra plans on a Gmail account, until 9 January 2027. Missions on this computer use it through OpenCode or Pi with their own sign-in, never through Orb's router. {GOOGLE_PLAN_NOTICE}</>}
      >
        <For each={googlePlanRows().filter(row => row.installed)}>{row => (
          <SettingsRow
            title={NAMES[row.harness]}
            desc={row.signed_in && row.status !== "reconnect" && row.status !== "ended"
              ? googlePlanStatusLabel(row)
              : <>{googlePlanStatusLabel(row)}<Show when={row.status !== "ended"}> · run <code>{row.login_command}</code> in a terminal</Show></>}
            status
          >
            <Show when={row.status !== "ended" && (!row.signed_in || row.status === "reconnect")}>
              <button type="button" class="s-btn" onClick={() => void copyText(row.login_command)}>Copy command</button>
            </Show>
          </SettingsRow>
        )}</For>
      </SettingsCard>
    </Show>
  );
}
