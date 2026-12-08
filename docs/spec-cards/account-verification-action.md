# Spec Card: "Verify with Google" on a failed turn

- **Covered files:**
  - Core: `lean/OrbCore/OrbCore/RemoteDispatch.lean` (`antigravityVerifyAction?`,
    `turnErrorPayload`, used by the remote job poller when a turn fails),
    `lean/OrbCore/OrbCore/Control.lean` (`recordLocalAntigravityOutcome`, emitting the same
    `error` event when a local Core-account turn fails on Google verification),
    `lean/OrbCore/OrbCore/Store.lean` (`renderStoredMissionEventJson` keeps `code` and
    `account_action` of an `error` event in `metadata`).
  - Desktop: `orb/src/accountAction.ts` (model), `orb/src/accountVerification.ts` (URL, loaded on click), `orb/src/VerifyAccountActions.tsx` (buttons),
    `orb/src/transcriptModel.ts` (the error row keeps `accountAction`), `orb/src/stream.ts`
    (stored events), `orb/src/Transcript.tsx`.
  - Android: `OrbAccountAction.kt` (model), `OrbAccountVerifyCard` in `OrbQuestionsAndQuiz.kt`,
    `OrbConversationPage` in `OrbConversation.kt`.
  - Fixture: `shared/orb-spec/fixtures/account-verification-action.json`, replayed by
    `lean/OrbCore/OrbCore/AccountActionTests.lean` (`orb-core-test`),
    `orb/tests/account-verification-action.test.tsx` and `OrbAccountActionTest.kt`.
- **Intent:** when Google refuses a turn until the owner verifies the Antigravity account the turn
  used, the owner can open Google's verification from the error and retry, without Orb ever
  putting a Google URL, the account's email or a token in the transcript.

## Event

A turn that fails with the verification diagnostic (`OrbBin.ClaudeControl.isAntigravityVerificationError`
on the published message, so never an Orb refusal from `antigravityOrbRefusal?`) and whose
account is known emits:

```json
{"message": "Google asks the owner to verify this Antigravity account …",
 "code": "antigravity_verification_required",
 "account_action": {"kind": "verify_account", "provider_type": "antigravity", "provider_id": "<Orb provider id>"}}
```

`provider_id` is Orb's provider row id (a UUID or `cliproxyapi:antigravity:<digest>`); an id
containing `@` is never published. Without a known account, another harness or another failure,
the event is the plain `{"message": …}`. History reads carry the two fields in `metadata`; live
sync frames carry them at the top level.

## Resolution: owner and admins only

Clients resolve `provider_id` against `GET /api/ai/providers`. Core renders an account in full
(`added_by_me`, `account_email`) only to the member who added it and to admins
(`renderHydratedProviderForCaller`), and scrubs `verification_url` and the email from other
members' usage (`projectMemberProviderUsageJv`). A client shows the action only when the listed
account has the action's `provider_type` and the viewer is an admin or `added_by_me` is true;
anyone else sees the plain error with its usual actions (desktop: Resume).

The button opens the page Inference's Verify link opens for that account (`verificationUrl` /
`antigravityVerificationUrl`): the usage entry's `verification_url` when it is `https://`, else
`https://accounts.google.com/AccountChooser?continue=https%3A%2F%2Fantigravity.google%2F&Email=<email>`.
Both desktop and Android display the resolved account's label/email (and owner username to admins
viewing another member's shared account) alongside the button, resolved client-side from
`/api/ai/providers` so the transcript never stores emails.

**Retry** sends the desktop Resume prompt (`resumePrompt`, fixture `retry_prompt`). Core parks an
account Google wants verified for six hours (`settleAntigravityQuotaFailover`); Inference's
"Check again" (`/antigravity/recheck`) clears `needs_verification` once the owner has verified.

## Not covered

Turns run on the Core host directly (non-node, non-client) emit their own errors and carry no
`account_action` yet; local-login turns on this computer have no Core `provider_id` and link
directly to Google's AccountChooser.
