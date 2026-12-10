# Google AI Ultra plan in OpenCode and Pi

Google's pilot (9 December 2026 to 9 January 2027) lets a personal Google AI Ultra plan on a
Gmail account power a few third-party coding apps, OpenCode and Pi among them, from a monthly
allowance separate from the Gemini app, AI Studio and Antigravity limits. Source:
<https://aistudio.google.com/docs/google-ai-plan-in-other-apps>.

## How Orb uses it

Google forbids using the plan through unlisted apps, plugins or proxies. Orb therefore uses it
only through the official harnesses, on the computer where the user signed in:

| Harness | Version | Provider | Sign-in |
| --- | --- | --- | --- |
| OpenCode | >= 2.5.1 | `google-ai-plan/…` | `opencode auth login google-ai-plan --method google` |
| Pi | >= 1.9.0 | `google-ai-ultra/…` | `pi auth login google-ai-ultra` |

Models: `gemini-4-hydrogen`, `gemini-4-neon`, `gemini-4-carbon`, `gemini-3.5-flash-lite`.

- The harness talks to Google itself with its own Google-approved client and its own
  DPoP-bound sign-in. Orb passes the model through and never reads, copies or forwards the
  token (`OrbBin.GoogleAiPlan`).
- Plan models run only in a mission on this computer that uses this computer's own account for
  the harness. `orb-locald` refuses them on Core accounts, and Core refuses them in every turn it
  runs (`GoogleAiPlan.refusal?`), so they never reach Core's router or a fleet machine.
- Orb knows the plan only from the harness: `opencode auth list`, `pi auth check`, and the error a
  plan turn ends with (`GoogleAiPlan.classify?`: monthly allowance used, sign in again, account
  not eligible, pilot ended). `orb-locald` keeps the last status per harness in
  `google-ai-plan.json` in its state directory and answers `local_google_ai_plan`.
- The desktop's Inference page shows the plan per harness, with the sign-in command to run in a
  terminal (Google ends a sign-in after 7 days). The models appear in the OpenCode and Pi
  pickers on this computer once signed in, with Google's Unpaid Services notice: Google may log,
  review and use those prompts and code.
- After 9 January 2027 the models disappear and any turn that names one is refused.

Android cannot run local harnesses, so it has no counterpart.
