# Version skew: tell the user when the app is far behind Core

Status: desktop, iOS and Android; rule checked against
`shared/orb-spec/fixtures/version-skew.json` on every platform.

## Why

On 30 Nov 2026 Thomas's laptop ran a desktop build several PRs behind prod
and nothing said so. Bugs he hit were already fixed on Core's side of the
pair, or were caused by the mismatch. The app knew its own build and Core
reported its own (`GET /api/health` → `build`), but nobody compared them.

## Build stamps

A build stamp is `{ sha, time, commits }`: the commit, its commit time (epoch
seconds) and the number of commits on its history. Any part may be unknown.

| Side | Where it comes from |
| --- | --- |
| Core | `GET /api/health`: `build` (`ORB_BUILD_SHA`), `build_time` (`ORB_BUILD_TIME`), `build_commits` (`ORB_BUILD_COMMITS`). `scripts/ops/orb-deploy` `set_build` writes all three into the unit's `30-build.conf`; the count is left out from a shallow clone. Fields appear only when numeric, and only next to `build`. |
| Desktop | `vite.config.ts` defines `VITE_ORB_BUILD` (short sha), `VITE_ORB_BUILD_TIME`, `VITE_ORB_BUILD_COMMITS` from git, or from `ORB_BUILD_ID` / `ORB_BUILD_TIME` / `ORB_BUILD_COMMITS`. A build with a pinned `ORB_BUILD_ID` (CI input hash, Nix) reads only the env so it stays reproducible; the Nix flake passes `self.lastModified` and, when known, `self.revCount`. |
| iOS | Info.plist `OrbBuildSHA`, `OrbBuildTime`, `OrbBuildCommits`, empty in the repo and filled by `ci_scripts/ci_pre_xcodebuild.sh` on Xcode Cloud archives. |
| Android | `BuildConfig.ORB_BUILD_SHA` / `ORB_BUILD_TIME` / `ORB_BUILD_COMMITS`, from env or git in `app/build.gradle.kts`. |

A shallow clone's commit count is wrong, so every producer leaves the count
out there instead of guessing.

## Rule

`buildSkew(client, core)` (desktop `orb/src/buildSkew.ts`, iOS
`OrbBuildSkew.buildSkew` in `OrbDebugInfo.swift`, Android
`OrbBuildSkew.buildSkew` in `OrbBuildSkew.kt`):

1. No notice unless both shas are known hex shas (7–40 chars) and neither is a
   prefix of the other (case-insensitive). Same build → no notice, whatever
   the other fields say. A `dev` build or an older Core without `build` never
   shows one.
2. Notice (`commits`) when both counts are known and Core is **5 or more
   commits** ahead.
3. Otherwise notice (`age`) when both times are known and Core's commit is
   **24 h or more** newer.
4. Otherwise no notice. An app newer than Core never shows one. Unknown is
   always "no notice": a false alarm teaches people to ignore the note.

`buildSkewMessage(skew)` is the same text everywhere:

- `This app is N commits behind Orb on the server. Update it to get the latest fixes.`
- `This app is about N day(s) older than Orb on the server. Update it to get the latest fixes.`

## Presentation

Calm and visible, never a modal, never blocking.

- **Desktop:** a small bordered chip in the title bar (amber dot, "N commits
  behind server" or "Older than server", full message as its tooltip and for
  screen readers) with a dismiss button. Rechecks `/api/health` on connect and
  every 30 minutes.
- **iOS / Android:** a one-line card in the Home banner stack, under the
  approval banners, with a dismiss button. Rechecked when the app comes to the
  foreground (iOS) or every 30 minutes while visible (Android).
- Dismissing hides the note until Core's build changes; it is not persisted,
  so a restart shows it again while the gap remains.
