# Orb overlays

Desktop/web overlays use SolidJS, CSS variables, and the primitives in `orb/src`.
No additional UI library is needed. Native iOS and Android are separate clients.

In `MissionFailure`, refreshing the same mission with the same failure text must preserve an open recovery dialog and its pending login. A different failure must replace the old recovery actions. See `orb/tests/google-plan-recovery.test.tsx`.

## Choose a primitive

- A task that blocks the underlying view: `Dialog`.
- One editable name or path: `NameDialog`.
- Confirmation before an operation: `ConfirmDialog`. Always pass `destructive` explicitly; use `true` for irreversible deletion and `false` for non-destructive confirmations (for example large file or folder background uploads).
- Page, panel, poll, connection, or action failure outside an open modal: `ErrorToast` (`Toaster`), centered across the active workspace panels (excluding the left navigation sidebar) and aligned flush with the centered content column when a single panel is open, without shifting underlying layout. Pass `background` for recurring poll/refresh errors so dismissing with `×` suppresses repeat ticks until recovery or explicit `Retry`.
- Non-error status, sync confirmation, or warning notice outside an open modal: `StatusToast` (`Toaster`, `role="status"`), optionally with `tone="warning"` or `timeout`. Never introduce page-specific `.banner` or `.notice` bars.
- An interrupted modal operation with technical details: `ErrorDialog`, or `ErrorNotice` / `Field` inside an open `Dialog` / `Popover` (where the background is `inert`). Persisted historical turn/tick failures and warnings in timelines (`MissionFailure`, `Transcript` `case "error"`, `FailedFold`) also use `ErrorNotice`, matching the conversation canvas (`--radius-lg` squircle, `1px` `--stroke` on `--bg-elev` in timelines and `--overlay-border` on `--overlay-field` inside modals/popovers, `15px` alert glyph, `13px` typography aligned with conversation prose, inline `` `code` `` pills, `.toast-link` external links, `26px` `.error-notice-link` / `.primary` pills, and `26px` `.toast-icon-btn` controls).
- Commands, including cascading submenus: `Menu` / `PopupMenu` and `MenuList`.
- A native form value with a fixed option set: `Select`.
- Searchable values, groups, loading/empty/error states or footer actions: `Picker`.
- Other anchored content: `Popover`.
- Delayed, non-interactive row details: `useTooltip`, backed by `Popover`.
- Image attachments: `Lightbox`, which uses a fullscreen `Dialog`.

`overlayLayer.ts` owns parent/child order, dismissal, inert backgrounds, focus scopes,
and `SlotActiveContext` suspension (so portalled `Dialog`, `Popover`, and `Toaster`
surfaces inside hidden keep-alive mission slots detach from `document.body` and
release `inert`/focus traps while preserving caller confirmation and draft state
until that slot becomes active again).
`overlayPosition.ts` owns placement, flipping, resizing and viewport margins.
Do not add business-specific global Escape/outside-click listeners, fixed positions,
z-index values, or new overlay backdrops. Put new behavior in the shared primitive.
Caret-driven autocomplete keeps focus in its editor using `trap={false}`; hover
previews additionally use `restoreFocus={false}` to avoid reopening on focus.
Their layout and dismissal still use `Popover`. Hierarchical folder browsing and
the multi-step machine transfer retain their business content inside `Popover`;
they share layer, focus and placement behavior, with no independent backdrops.

Non-overlay exceptions are explicit: the Find bar stays attached to its search
region, file panels are layout panes, and `Toaster` renders workspace-centered
bottom cards (excluding the left sidebar; shared by `ErrorToast`, `StatusToast`, biometric `ApprovalQueueCard` /
`BunkerModeCard`, undo announcements, and `notifyCopied` confirmations; every
card fills the Toaster's measured width, so a short confirmation never floats on
the seam between two panels). Compact, non-interactive queue
shortcut hints keep their local presentation; they cannot contain commands or
open child surfaces. Native `title` hints remain native. New interactive content
must use the primitives above.

The Bitwarden secret editor keeps one destination project for its picker, description,
and save request. When project discovery finishes after the dialog opens, it initializes
the destination from the selected project, configured default, or first available project.
A refresh preserves an explicit choice. Saving requires an available destination.

## Visual contract

Dark surface `#191919`, border `#333333`, one pixel. Light surfaces use the
corresponding `--overlay-*` tokens. Non-interactive tooltips (`.row-tip`, `.queue-tooltip`)
mix `--overlay-surface` at `84%` opacity with `backdrop-filter: blur(14px)` so they do not
stamp a 100% opaque cutout over the translucent sidebar or conversation pane; interactive
menus, pickers and dialogs keep solid `--overlay-surface`. Modal radius 12px, menus 8px, controls 6px.
Modal widths: compact 400px, standard 480px, wide 640px; fullscreen fills the window.
Content padding 16px. Footers have a top separator and 12px/16px padding.
Titles use 15px/500; body and controls use 13px. Inputs are 32px and buttons 28px.
The 16px viewport inset and scrolling body keep actions reachable in small windows.

Secondary actions are transparent; primary actions are neutral; red marks irreversible
actions. Focus and selection stay subtle and monochrome across all surfaces (modeled
after Cursor's neutral alpha stroke ramp):
- Text inputs, textareas and selects indicate focus solely by stepping their `1px`
  border to `--focus-border` (`outline: none; box-shadow: none`), never a `2px`
  accent ring or outer `box-shadow` halo (note: `:focus-visible` matches text inputs
  even on pointer click in CSS Selectors Level 4, so never attach an `outline` to
  `input:focus-visible` or `textarea:focus-visible`).
- Buttons, tabs, toggles and disclosures stay quiet on pointer clicks and show a
  `1px solid var(--focus-border)` outline on keyboard `:focus-visible` (`outline-offset: -1px`,
  or `1px` on solid primary buttons). Never introduce per-feature blue, purple or
  thick `2px` focus rings.
- Text selection uses the neutral `--selection-bg` token rather than OS accent blue.
- Anchored menu rows use the same neutral, full-row background for hover and keyboard
  navigation, with no left stripe or outline. A checkmark indicates the committed
  picker value; only the active row is highlighted. Search fields use a subtle
  existing-border change. Other popover buttons retain a neutral `1px` inset outline
  for keyboard focus. Menus and pickers share the 4px surface inset and matching
  inner corner radius.
Active search results are different from committed values. Arrow navigation must
never commit a value. Disabled options cannot receive an activation.

## Executable examples

Run `cd orb && pnpm dev` and open `/tests/overlays.html`.
The source is `orb/tests/overlay-gallery.tsx`. These examples are used directly by
`orb/tests/overlays.browser.spec.ts` in Chromium and WebKit.

Confirmation (gallery: **Confirm deletion**):

```tsx
<ConfirmDialog title="Delete folder"
  description="Delete Research notes and its contents? This cannot be undone."
  action="Delete folder" destructive onConfirm={close} onClose={close}/>
```

Form (gallery: **Provider form**, abbreviated):

```tsx
<Dialog title="Connect a provider" dirty={dirty()} busy={saving()} onClose={close}
  footer={requestClose => <>
    <DialogButton onClick={requestClose}>Cancel</DialogButton>
    <DialogButton variant="primary" disabled={saving()} onClick={save}>Save</DialogButton>
  </>}>
  <Field label="Account name" description="This name is shown on all devices.">
    <input class="s-input" value={name()} onInput={e => setName(e.currentTarget.value)}/>
  </Field>
</Dialog>
```

Picker (gallery: **Choose model**):

```tsx
<Picker label="Models" searchLabel="Search models" anchor={anchor()}
  items={items()} selected={selected()} onSelect={select} onClose={close}/>
```

Pass `loading`, `error`, `onRetry`, `emptyLabel`, `noResultsLabel`, and `footer`
when the data source needs those states. Do not silently show an empty list on failure.

## Copy and focus

Use specific titles/actions: “Rename agent”, “Create project”, “Delete folder”.
Use “Cancel” for cancellation, “Close” for information, and “Keep editing” when
preserving a draft. Use ellipses only when the command opens another step.
Descriptions belong under the title, without truncation. `Field` associates its
label, description and inline error with its control. Technical details can collapse;
the actionable explanation remains visible.

A modal traps focus and makes the underlying application inert. Closing restores
focus with `preventScroll`. A child receives Escape first; closing it leaves its
parent open. Submenus support arrows, Home/End, activation, Escape and ArrowLeft.
Pickers focus search initially, or the selected enabled option when search is
disabled. Only one option is active; arrows move it without committing, and
Enter or Space commits it (Space remains text in search). Refreshing options
preserves the active ID. For a modal draft, pass `dirty` and route Cancel
through the footer's `requestClose`; X, Escape and outside clicks use the same path.
Reusable form actions use `DialogActions` to stay in the fixed modal footer, or
render inline when the form is embedded in a page. `CronForm` registers its persisted-draft guard through `DialogCloseContext`, so
all close requests use its confirmation and clear the saved draft only on discard.

Set `busy` synchronously before awaiting a mutation; also guard the handler itself.
Keep the view, input and actionable error on failure. Never intercept unmodified
Enter globally, textarea Enter, or IME composition. `NameDialog` uses native form
submission and checks composition. Native form selects retain their change semantics.

## Add or change an overlay

1. Choose the primitive above and pass business data/callbacks.
2. Keep state and API requests in the caller. Supply dirty/busy/error/disabled state.
3. Add the example to the executable gallery if it introduces a new visual family.
4. Test parent/child focus and dismissal, disabled choices, failed requests and retry.
5. Run `pnpm build`, relevant Vitest tests, and
   `pnpm exec playwright test --config=playwright.overlays.config.ts`.
6. Review both themes and 390px layouts. Update reference screenshots intentionally.

The gallery uses test data only. Installed-app acceptance uses existing records and
cancels Rename, deletion, provider, SSH, cron and project forms. It must not delete
real data, save credentials, submit authentication or replace existing drafts.
