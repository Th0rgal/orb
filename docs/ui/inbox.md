# Inbox presentation

Android notification focus resolves against cards and working missions together.
If the confirmed head is working, consume focus and reveal its individual row rather
than opening a reply or peek on the superseded card.

Run `pnpm exec playwright test --config=playwright.inbox.config.ts` from `orb/`
for the dedicated Chromium/WebKit checks. Committed visual references are macOS
captures and are compared by this configuration on macOS. The general browser
suite and Linux runs retain every behavior assertion without comparing against
another platform's font rendering.

The Inbox uses separate rounded message cards with a quiet border, neutral selected rows,
13px content, a 15px title, and 28px controls. `orb/src/Inbox.css` owns its layout
and reuses the surface, control radius, focus and theme tokens from the
[overlay contract](overlays.md). Filters use an underline for the current view
and a quiet filled background for the current project. Status colors describe
agent state; routine actions remain neutral.

Message cards use the shared 12px corner radius and 8px spacing. Hover,
selection, preview and the inset keyboard focus border follow the same rounded
surface. Individual action controls retain the shared control radius.

Keep the saved conversation title unchanged, using the same `displayTitle` as
its header. The Inbox must never substitute a generated headline, rewrite a
renamed title, or truncate its stored text. CSS may ellipsize the visible row.

A quiet source label distinguishes `AI summary` from an extracted `Latest
update`. The v7 digest contains a one-sentence mission context, optional context details, a short result, an optional unresolved issue,
an optional user decision, and up to two explicit reply drafts. It never
creates a title. Summaries describe recorded claims, not independent
verification. Their source excerpts must match the supplied message snapshot;
the optional Sources disclosure opens the original transcript. Only an exact,
current digest may supply decisions, unresolved issues, suggestions or sources.
Older cached summaries can keep the result visible during refresh.

Peek starts with a one-sentence `Context` above the AI summary: what the mission
is about, using its objective and user requests, not a generic latest "status?"
message. It never replaces the saved title. The context disclosure starts closed
and expands to optional scope details and the latest request. Without a current
digest, use the extracted mission objective/request as a clearly labelled context.
The result follows, then any unresolved issue and concrete `To decide` input.
Sources are secondary evidence, closed by default below the conversation toggle;
opening a source reveals and highlights the matching transcript passage.
The original `Original conversation` is folded by default, and expands for
live replies or on request. Suggested replies show their full text and only
append to the draft; they never submit or run operations. The `Suggested actions`
row also offers `Mark done & archive` (the existing archive operation with Undo)
and `Delete…` (the shared sidebar confirmation and deletion pipeline). These
are explicit product controls, never LLM-generated operations. Only deletion
uses a subtle red treatment. Disable both while the mission is running or a
mutation is pending; deletion still rechecks live state in the existing workflow. Do not restore the
old generic chips with hidden extra instructions such as opening a PR.
Suggested actions display number badges (1–9) in their visual order. Outside editable
fields, a number activates that same button on the focused, open card; disabled
actions stay disabled and deletion still opens confirmation. Pending permission
questions retain their own number keys. Typing after T inserts digits into the
composer without invoking an action.
Avoid duplicate total counts, goal badges and
nested card borders. The compact settings icon retains the current AI model
in its accessible label and tooltip.

Keep the triage model and operations in `Inbox.tsx` / `inboxModel.ts` unchanged
when adjusting presentation. In particular, viewing or replying must not drop
a row from under the user, running agents remain behind the working toggle,
and unread state, undo, pending operations and saved composer drafts retain
their existing semantics. A fast-close guard flushes typed composer content even
if IndexedDB hydration has not completed; reads also see pending writes so
reopening cannot restore an older value. Closing an untouched composer before
hydration must never erase its saved draft.

The title and row actions share stable grid space on desktop: hover must not
move or truncate the title differently. At narrow widths, actions move onto
their own line and remain visible. A focused control also selects its row for
keyboard triage. The filter tabs use Left/Right, Home/End and roving Tab focus;
project filters expose their pressed state. Peek remains an inline region,
uses the shared Transcript and Composer, and delegates child overlays to the
shared layer manager.

The active row title is the list's single Tab entry; its actions follow it.
Down/Up or J/K move actual focus between rows, Home/End reach the first/last
row, Space toggles the selected preview and closes any previous one, T focuses
the follow-up in an open preview, R replies and
Enter opens the thread. In the follow-up, Enter sends and Shift+Enter adds a line. Down from a filter
enters the first row. While Inbox is visible, Space from the sidebar returns to
the last focused row (or the active filter when empty) without opening its
preview and dismisses the overlay sidebar on narrow screens; Enter still activates
the sidebar destination. Closing Peek returns focus to the row without scrolling;
marking it done advances focus. Opening a different preview, by keyboard or
mouse, preserves each conversation’s draft and keeps only one preview open.
Leave native disclosure keys, text selection,
textarea movement, IME and child overlays alone.
If the window has just crossed the narrow breakpoint, a Projects shortcut opens
the sidebar and focuses its first project even when the resize notification
arrives after the shortcut.

Do not add opacity entrance animations to Inbox rows. They must paint even
when opened in a background macOS WebKit window. Long summaries are bounded
in the list and expand in Peek; the original content remains in the conversation preview. The
preview context wraps, and its transcript scrolls independently.

## Verification

Run from `orb/`:

```sh
pnpm build
pnpm exec vitest run tests/inboxModel.test.ts tests/inboxDigest.test.ts tests/missionCache.test.ts tests/skills-settings.test.tsx tests/composer-draft-lifecycle.test.tsx tests/composerDrafts.test.ts
pnpm exec playwright test --config=playwright.inbox.config.ts
```

The browser configuration runs Chromium and WebKit. The existing triage and
rich-transcript tests cover interactions, replies, archive/undo, images,
attachments, and scroll retention. `tests/inbox-ui.browser.spec.ts` adds light
and dark references for the list, empty state and preview, including 390px,
stable hover geometry, keyboard filters, row focus and draft restoration.
Only update reference PNGs after visually reviewing the changes.

For installed verification, open Inbox in the candidate build, inspect its
list, switch filters, expand working agents and open/close Peek. Do not send
messages or mark real conversations done merely to validate appearance.
Record the installed source hash and bundle identity separately from browser
fixtures; fixtures do not prove installed behavior.

Inbox defaults to agents started directly by the operator. Child/callback missions
and Hermes-origin missions (including legacy origin tags and missing controller
session IDs) are excluded before classifying pending interactions. Their failures
also do not make a read parent unread or urgent by themselves. Settings → Inbox →
Include autonomous agents opts into those updates, with the same scope applied to
the list, unread count and background digest prefetch. Existing settings without
the preference default to off. Child details remain available from their parent.

Server-scheduled provider recovery stays in Working with a neutral `Recovering` badge. It is not ready for review and does not expose an extra Retry action while a retry is already scheduled. A live permission question still takes priority.

## Browser fixture contract

Fixtures that mount App must return a complete privilege-access snapshot with an
explicit `bunker_state`; a catch-all `{}` or `[]` is not the privilege API contract.
An ordinary Inbox fixture uses state 0. The triage regression also runs with state
2 and verifies that the real Bunker warning remains visible alongside the archive
Undo toast. Assertions identify the intended toast by its action text, without
assuming the global toast collection has only one item or dismissing security
warnings to make the test pass.

### Cold startup in the shared desktop UI

The WebKit and hybrid sidebars render the Inbox navigation immediately. For each
connection, the first numeric badge waits for Core receipts and preferences, a
full current and recent-completed response, and the bounded mission window of
each live project in the catalog. A failed or partial initial load retries while
the navigation stays quiet. Opening the panel uses the same mission union.
The cold-start browser test records the first displayed count and IDs, the IDs
before and after the first visit, and elapsed time to the sidebar and badge.

### LeanUI trial

The live navigation badge and Inbox items use the same user-scoped snapshot.
After sidebar bootstrap, the native reader combines the same Core sources as a
refreshed GTK sidebar: loaded project history and eligible older open missions,
the latest 100 completed missions, and the current 200 missions with their
ancestors. Core bounds each collection before returning it. Each project contributes
its recent history and eligible older open work under the shared project-history rules.
Missing ancestors are fetched as summaries. A refresh has a four-second HTTP
budget and can resume validated windows on the next poll. Only a complete
set of sources replaces the previous badge. Within a subscription the reader reuses
completed project windows for up to 30 seconds. It refreshes current missions, recent
completions and user receipts on each poll. An off-page
item carries the summary needed to open its transcript. Opening Inbox leaves receipts untouched. Opening an item or choosing
Mark read acknowledges only its displayed response timestamp and observed Core
entry version. Another user can still see the same shared mission as unread.
A newer response becomes unread again. Ctrl/Cmd+I opens Inbox, Up/Down moves
between items, and Tab and Enter activate the displayed controls.

GTK receives its badge from the Web Inbox projection. Web and LeanUI both
prioritize replies needing attention over ready results and honor the user's
Inbox preferences and signed seen timestamps. Both apply project membership,
client placement, BTW ancestry, scheduled recovery and unread child failure
rules. A completed mission carrying only an `archived` tag remains eligible
under Solid's unread classifier. An acknowledged mission is ineligible.

The parity test calls the GTK data loaders and Inbox union, gives the native
reader the same underlying collection, and compares the ordered IDs. Web also uses local pending missions, cached hierarchy links and
observed transcript interactions, and offers digest previews. LeanUI opens the mission transcript
directly and writes the per-user seen receipt.

To capture the IDs of the visible badges for a read-only comparison, evaluate
`window.orbInboxBadgeIds()` in the GTK Web Inspector and launch the LeanUI
trial with `ORB_TRACE_INBOX_IDS=1`. Its stderr prints `Inbox badge IDs:` when
the displayed snapshot changes. Capture both for the same account and selected
mission. Opening an unread conversation changes the receipt being compared.

## Android notifications

`OrbNotificationModel.plan` (Android, `OrbNotificationModel.kt`) derives the
shade from the Inbox items in one place; `OrbNotifications.reconcile` only
renders it. Tests: `OrbNotificationModelTest`.

- **Overview.** Running missions, unread completions and unread failures share
  one silent, updating notification (`3 running · 2 ready`). It reuses the
  background-connection (foreground service) notification, so there is no
  second permanent card. Expanding it lists up to six short lines, failures
  first.
- **Needs you.** Only a pending question, an approval or plan review, a blocked
  mission, or a finished turn that asks a question gets its own card. These are
  the only interruptive notifications. The card title is the short mission
  name; the subtext is `Needs you · <project>`; the body is the actual
  question. Approvals get **Review**, questions get **Reply** (inline reply).
  Two or more cards collapse under an explicit group summary.
- **Content accuracy.** A failure shows the mission's own error (remote job
  error, `error`, last own text, `terminal_reason`), never the AI summary,
  which may describe an earlier successful turn. A completion uses the AI
  summary only when it was written for the current update.
- **Lifecycle.** A card's identity is its pending call id (or state, status
  and question text): reconnects, summary refreshes and timestamp bumps never
  re-alert, and a dismissed card stays dismissed until the question changes.
  Cards for missions that were read, resolved or resumed are removed.
- **Icons.** The status bar uses the monochrome `ic_stat_orb` glyph; the large
  icon is the Orb image with a colour + symbol badge (amber `?`/`!`, red `×`,
  green `✓`). No emoji prefixes.

Desktop has no OS-notification equivalent of this overview yet (parity gap).
