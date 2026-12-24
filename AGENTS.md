# Core — guide for coding agents

Read this file before changing the repository. For runtime incidents on a
deployed instance, read [DEBUGGING.md](DEBUGGING.md) first: debug on the
server, not locally.

## Principles

These come first. When a change trades one of them away, say so in the PR.

1. **Simplicity and reliability before features.** Prefer the smallest change
   that is obviously correct. Delete code instead of adding a flag, a second
   path, or a special case. If a fix needs a workaround, find the cause first.
2. **One good abstraction over copies.** Before adding a component, store,
   parser or service, look for the existing one and extend it. A behaviour
   implemented twice (two parsers for the same markup, two ways to merge a
   mission, two approval flows) is a bug waiting to happen. Put shared
   decisions in one pure Lean 4 implementation. Keep effects and presentation
   in platform adapters. See [shared behavior](docs/shared-behavior.md).
3. **State has one owner.** Each piece of client state has a single source of
   truth and a single merge function. A partial, empty or failed response
   never erases data it does not own; removal comes from an explicit event.
4. **Specs before tricky fixes.** For behaviour that has regressed before
   (sidebar hierarchy, streaming, overlays, Inbox), write or update the spec
   in `docs/` and add a test that replays the failing order of events.
5. **Security is not a follow-up.** Never log prompts or secrets, sanitize
   anything rendered from agent output, and keep authorization checks in Core.
   Fix review findings before merging.

## Clients: desktop and Android

The iOS app is discontinued and its code was removed; do not add iOS code or
iOS mirrors.

### Feature parity

- **Desktop and Android stay at feature parity.** A user-visible feature or
  fix on one ships on the other in the same PR, or in a follow-up PR opened at
  the same time and linked from the first. If a platform genuinely cannot do
  it, write why in the PR.
- **Android tracks desktop**, adapted to the platform's UX (sheets instead of
  side panels, long-press instead of hover, share sheet instead of file
  dialogs), not copied pixel for pixel. When a desktop feature lands without
  Android, note the gap in the PR.
- For a shared decision, extend the existing Lean kernel or OrbClient.
  Use the generated WASM interface where applicable on desktop and
  [lean-native](https://github.com/Th0rgal/lean-native) via NDK/JNI on Android.
  Keep Compose and desktop UI native to their platforms. Replay identical
  traces from `shared/orb-spec/` through the shipping adapters. Document
  legacy divergence and remove duplicate logic as each migration lands.
- For recurring failures, link a short independent behavioral spec to the
  production function, reachable success and failure traces, a useful safety
  and progress argument, and a regression that fails when the guard is broken.
  Keep proof-only modules out of runtime imports. Test actual I/O on target.

### UX and performance

The app must feel instant and calm. Treat these as requirements, not polish:

- **No unnecessary redraws.** Use fine-grained updates; never replace a whole
  list or transcript when one row changed. Timers, clocks and streaming text
  update only the nodes that show them. Memoize expensive renders (markdown,
  diagrams, code highlighting) by content.
- **Optimistic feedback where it is safe.** Create, move, archive, destroy,
  send: update the UI immediately, reconcile with the server, and roll back
  visibly with an inline error and Retry on failure. Do not optimistic-update
  anything irreversible that the server may refuse for security reasons.
- **Skeletons, not spinners or blank screens**, for content that is loading,
  sized like the final content so nothing jumps.
- **No layout jumps.** Keep scroll position across updates, never scroll the
  user somewhere they did not ask to go, and reserve space for content that
  will arrive.
- **Lazy-load heavy dependencies** (renderers, viewers) and keep startup and
  transcript open time flat. Measure before and after a performance change
  (trace, frame timings, or a browser test assertion) and put the numbers in
  the PR.
- **Quiet, unified focus and selection (Cursor-style).** Never add per-feature
  `outline` colors (blue/purple/accent) or outer `box-shadow` focus halos. Text
  inputs, textareas and selects show focus solely by stepping their `1px`
  border to `--focus-border` (`outline: none; box-shadow: none` — remember
  `:focus-visible` matches text inputs on mouse click too). Buttons, tabs and
  disclosures stay quiet on pointer click and use the shared `1px solid
  var(--focus-border)` `:focus-visible` stroke; text selection uses
  `--selection-bg`. Compose settings pages from `SettingsCard` / `SettingsRow`
  (`orb/src/SettingsCard.tsx`) and modals/forms from `Dialog` / `Field`
  (`orb/src/Dialog.tsx`, see `docs/ui/overlays.md`), never raw ad-hoc `.s-row`
  markup.
- Check light and dark mode, large text sizes on mobile, and keyboard use on
  desktop.

### Android releases

Every change under `android_dashboard/` that users can see ships to testers:
bump `orbVersionCode` (and always bump `orbVersionName` for a feature or big
change) in `android_dashboard/gradle.properties`. One version bump per PR is
enough; do not bump in every commit.

## Repository map

| Path | What it is |
| --- | --- |
| `lean/OrbCore/`, `lean/OrbNode/`, `lean/OrbLocald/`, `lean/OrbBin/` | Native Lean 4 (`v4.37.1`) backend (`orb-core` API server, `sandboxed-node` remote runner, `orb-locald` desktop RPC/transport daemon, MCP & CLI binaries; zero Rust files remain in the repo) |
| `lean/Orb/Kernel.lean`, `lean/Orb/Spec.lean`, `lean/LeanSys/` | Formal Lean 4 (`v4.37.1`) orchestration, proxy, mission lifecycle & cross-client projection kernel (`0 import Lean`, `0 sorryAx`, exports recorded in `shared/orb-spec/kernel_abi.json`, extracted to `shared/orb-spec/cabi/orb_kernel_unboxed.c` and `orb/src/assets/orb_kernel.wasm`) |
| `orb/`, `macos_shell/`, `lean/OrbDesktop/` | Orb desktop client: SolidJS + Vite in `orb/src`, native AppKit + `WKWebView` shell in `macos_shell/main.swift` (serving bundled `dist/` via `tauri://localhost` `WKURLSchemeHandler`), native Linux Wayland + Vulkan 1.3 + WPE WebKit shell in `lean/OrbDesktop/` (`--leanui-wpe` default, `--leanui` pure native, `orb-webview-host`), and Lean 4 `orb-locald` |
| `android_dashboard/` | Android app (Jetpack Compose + shared JNI kernel) |
| `docs-site/` | Nextra documentation site |
| `shared/orb-spec/` | Shared kernel ABI manifest, C-ABI translation unit, and cross-client JSON test fixtures |
| `catalog/`, `capabilities/` | Model catalog snapshots and the capability matrix checked in CI |
| `scripts/`, `deploy/`, `docker/` | Operational & build scripts (`build_orb_bins.sh`, `orb_desktop_dev.sh`), systemd units, Docker entrypoint |
| `docs/` | Reference documentation; `docs/archive/` holds design history |

## Desktop fast local update workflows (`orb/`, `macos_shell/`, `lean/OrbLocald/`)

Orb Desktop has no Rust or Tauri build step. Choose the fastest workflow that covers the layer you touched:

1. **Instant HMR (`<100 ms` UI/CSS hot reload, zero rebuilds):**
   ```bash
   ./scripts/orb_desktop_dev.sh          # or: pnpm --dir orb desktop:dev
   ```
   Builds `orb-locald` + `macos_shell` once via `turbo-lean`, starts Vite on `http://127.0.0.1:1430/`, and launches the native shell pointed at `ORB_DEV_URL=http://127.0.0.1:1430/`. Or attach an already-installed `/Applications/Orb.app` to a running Vite server:
   ```bash
   (cd orb && pnpm dev --host 127.0.0.1 --port 1430 --strictPort) &
   ORB_DEV_URL=http://127.0.0.1:1430/ /Applications/Orb.app/Contents/MacOS/orb
   ```
2. **Fast UI-only bundle update (`~10 s`, skips Lean & Swift compilation):**
   When only `orb/src/**` or `orb/index.html` changed and you want the standalone `/Applications/Orb.app` Dock app updated immediately:
   ```bash
   ./scripts/orb_desktop_dev.sh --ui-only --install   # or: pnpm --dir orb desktop:ui
   ```
   Rebuilds `orb/dist`, `rsync`s it into `/Applications/Orb.app/Contents/Resources/dist/` (served at `tauri://localhost/` so WebKit `localStorage` is preserved), stamps `CFBundleVersion`, and re-signs the bundle.
3. **Full native + UI bundle install (`turbo-lean` incremental):**
   When `lean/OrbLocald/**`, `lean/OrbDesktop/**`, `macos_shell/main.swift`, `scripts/orb-signer-linux.py`, or `orb/scripts/build-signer.py` changed:
   ```bash
   ./scripts/orb_desktop_dev.sh --bundle --install    # or: pnpm --dir orb desktop:install
   ```
   Compiles `orb-locald` + `sandboxed-mcp` incrementally via `scripts/build_orb_bins.sh --only orb-locald --only sandboxed-mcp` (`turbo-lean build --jobs 2`), compiles `macos_shell/main.swift` + `orb-signer`, builds `orb/dist`, stages `macos_shell/build/Orb.app`, and syncs `/Applications/Orb.app`.

## Build and test before pushing

**Lean is compiled once per change, by CI.** Do not pre-build or pre-test the
Lean binaries on spark, uruk or agent-core to validate a PR: push it and let CI
build and test it. CI's Test job publishes the binaries it tested for that exact
Git tree, and `orb-deploy` installs those instead of compiling again
([docs/ci/build-once.md](docs/ci/build-once.md)). Build locally only to debug a
compile error or to iterate on a failing test, and then seed turbo-lean from CI
first with `python3 scripts/orb_release.py cache-pull`. To land several ready
PRs, test them once together with `scripts/batch_merge.py`
([docs/ci/batch-merge.md](docs/ci/batch-merge.md)).

CI runs all of these; when you do need a local check, run the ones for the area
you touched.

```bash
scripts/build_orb_bins.sh --only orb-core-test --only orb-locald-test --only orb-spec-runner
turbo-lean --json audit-spec lean/Orb/Spec.lean
scripts/harness_contract_tests.sh
scripts/check-capability-matrix.sh
/opt/homebrew/bin/python3 scripts/check_state_inventory.py
(cd orb && pnpm install --frozen-lockfile && pnpm build && pnpm check:bundle && pnpm test && pnpm test:browser)
```

Always open a PR for `master`. Wait for every blocking check to pass.
Only the [two named CI advisories](docs/ci/batch-merge.md) can remain
pending or fail without delaying a batch. The person landing the batch
owns follow-up on each failed advisory. Things CI checks that are easy to miss:
zero `.rs` files remain in the repo and every C shim stays `<= 220` LOC; Lean
must pass `turbo-lean --json audit-spec` with no horizontal-packing warnings;
Android unit tests load the JNI kernel once per JVM, so tests fork per class.

For Android changes, also run `./gradlew :app:testDebugUnitTest
:app:assembleDebug` in `android_dashboard/`. Boot emulators only for the check
and shut them down afterwards.

### Which CI jobs a change runs

`ci/domains.toml` decides, through `scripts/ci_plan.py`, which jobs a pull
request runs; the `plan` job of `ci.yml`, `kernel-abi.yml`,
`leanui-parity.yml` and `android-apk.yml` reads it. The rule, enforced by
`scripts/test_ci_plan.py`:

- Docs-only, Android-only and desktop-UI-only (excluding inputs embedded in Lean) changes never run
  the Lean `Test` job or LeanUI `parity`.
- LeanUI `parity` runs only for `lean/OrbDesktop/**` (LeanUI), the shared Lean
  kernel (`lean/Orb/**`), embedded JSON catalogs and the scripts and reference files the job reads.
- The Android APK builds only for `android_dashboard/**` and the
  `shared/orb-spec` fixtures its unit tests read.
- A path no domain claims, or a change to CI itself, runs everything (fail
  safe). Pushes to `master` run everything their workflow's push `paths`
  select; for parity and the APK those filters must match the overlays in
  `domains.toml`, and the test checks they do.

When you add a directory or a file a job reads, add it to `ci/domains.toml`
(the planner test fails on any tracked file no domain claims).

When changing dependencies, update the planner, workflow filters and selection
tests together. Include generated bindings and cross-language consumers.
Follow [CI methodology](docs/ci/fast-ci-methodology.md) for merge, advisory
and release checks. Verify selected checks on the current candidate before
merge. A missing result or cache hit cannot establish success.

## Execution architecture

This document describes how Core executes missions after the per-workspace
harness refactor. The core change: **agent harnesses run inside
the target workspace**, so native bash and file effects are scoped to the correct
environment. The host proxy bash tools are no longer required for normal
missions.

## Local build resource budget

- Before starting a heavy Lean (`lean`, `lake`, `turbo-lean`) or native Android (`gradle`) build, check for active builds across **all worktrees**, not just this checkout:
  `pgrep -lx "lean|lake|turbo-lean|java"` (`pgrep -f` with the pattern inside your own command line matches itself).
- Run one heavy build at a time on this 16 GB Mac. Wait for an existing build; do not terminate another agent's work or silently offload it remotely.
- Prefer `turbo-lean build --project-dir <pkg> --jobs 2` (via `scripts/build_orb_bins.sh --only <bin>`) over raw `lake build`: `turbo-lean` caches module artifacts across incremental edits and bounds peak memory. Keep Lakefiles parseable by `turbo-lean` (keep `moreLinkArgs` expressions single-line).
- For routine UI-only desktop updates, use `./scripts/orb_desktop_dev.sh` (HMR) or `./scripts/orb_desktop_dev.sh --ui-only --install` (`~10 s`) instead of rebuilding Lean binaries.
- Reuse the checkout's existing `.lake/build` cache. Avoid deleting `.lake` or spawning parallel builds across worktrees on the same package. If memory pressure/swapping is high, defer new heavy builds and report which task is holding resources. Keep build ownership and command visible in updates.

## Building for the aarch64 Linux desktop on dgx-spark

The NixOS laptop (`m2air`, aarch64, 16 GB) is too small for a cold Lean build of Orb. `dgx-spark`
(aarch64, 20 cores, 119 GB) is the same architecture and needs no emulation; a Boat or lean.ci VM is
x86_64; the build script rejects cross-architecture requests. Use the native
aarch64 path documented in [docs/AARCH64_BUILDS.md](docs/AARCH64_BUILDS.md),
including `--target-arch aarch64`, Lean bootstrap and first-time orb-privd install.
Build on spark instead of locally.

- **Reach it over the personal mesh:** `ssh spark` (aliases `dgx-spark`, `spark-de79`; user `th0rgal`).
  The SSH config generated from `nixos-config/inventory/fleet.nix` supplies the address and the
  YubiKey-agent key. Do not add other keys to its `authorized_keys`.
- **It is a shared inference host.** Check `free -g` and `pgrep -lx "lean|lake|turbo-lean"` first; it
  often has under 10 GB free. One heavy build at a time, `--jobs 2` and a memory cap, as on any host.
- **Lean binaries (tests, `orb-locald`, an aarch64 Ubuntu host):** work in the dedicated checkout
  `~/work/orb` on spark and build with `turbo-lean` through `scripts/build_orb_bins.sh --only <bin>`.
  These link against Ubuntu's loader and do not run on NixOS as they are.
- **The NixOS desktop package (`orb-desktop` in `~/work/nixos/omarchnix`, what Alt+O launches):**
  build it directly in spark's Nix store (preferred over `--store ssh-ng://spark` when WireGuard
  is flaky or slow, because spark fetches the flake directly from GitHub and a `nohup` build
  survives mesh blips without stalling on `nix copy`):
  ```bash
  ssh spark 'nohup nix build --extra-experimental-features "nix-command flakes" \
    github:Th0rgal/omarchnix/<branch>#orb-desktop --no-link --print-out-paths \
    --max-jobs 2 --cores 4 > /tmp/orb-desktop.log 2>&1 </dev/null &'
  ```
  When WireGuard is steady, `nix build .#orb-desktop --eval-store auto --store ssh-ng://spark --no-link --print-out-paths`
  from `~/work/nixos/omarchnix` also works. Copying the result back
  (`nix copy --from ssh-ng://spark <path>`) is refused for an unprivileged user because the path is
  unsigned: either run the copy as root, add the laptop user to `nix.settings.trusted-users` in
  `nixos-config`, or `rsync` the output store paths into `~/.local/opt/orb-nightly/`. `--builders ssh-ng://spark` is ignored for the same reason.
- To pick up a new Orb commit, bump the `orb` input first: `nix flake update orb` in `omarchnix`.

## Parallel agent dispatch, reviews, and CI speedups

- **Route Lean/PR workers to build-capable fleet hosts:** Place `orb` build and PR missions on
  `uruk`, `ashur`, or `dgx-spark` (all three have `libssl-dev`, Lean toolchains, and `gh` /
  `development-identity` auth). Avoid `babylon`, `nippur`, and `lagash` for Orb builds/PRs.
- **Two-tier review cadence (Carbon first-pass + Neon re-verification):** Run a read-only
  Gemini 4 Carbon (`pro`) audit for the first pass on non-trivial PRs to catch architectural,
  concurrency, and security bugs. Once Carbon's findings are fixed with targeted commits and
  regression tests, use fast Gemini 4 Neon (`flash`) to re-verify those exact fixes rather than
  re-running a full Carbon pass.
- **Parallelize across disjoint surfaces:** Fan out parallel workers on non-overlapping trees
  (`lean/OrbCore/**` vs `lean/OrbDesktop/**` vs `lean/OrbBin/**`). When two PRs touch a shared
  file (e.g. `LeanUI/Runtime.lean` or `OrbDesktop/State.lean`), document the merge boundary up
  front so the second PR rebases in under two minutes.
- **Keep Nix CI scoped to what it builds:** `.github/workflows/nix.yml` builds `.#orb-core`
  (not `OrbDesktop`), so it excludes `!lean/OrbDesktop/**`; pure LeanUI PRs are verified by
  `CI/Orb Desktop Shell (LeanUI)` and `LeanUI parity/parity` instead of burning 45+ minutes on
  an unrelated `orb-core` Nix build.
- **Antigravity (`agy`) credentials on `agent-core`:** `orb-core` runs with
  `HOME=/var/lib/opencode`. If Gemini 4 models disappear from the Antigravity model dropdown,
  verify `/var/lib/opencode/.gemini/antigravity-cli/antigravity-oauth-token` (not `/root/`).

## High-level flow

1. User creates a mission with a workspace + agent (backend).
2. Core prepares a **per-mission workspace directory** and syncs Library
   skills.
3. Core writes **per-workspace config files** (`opencode.json`,
   `.opencode/opencode.json`, `.claude/settings.local.json`, `CLAUDE.md`).
4. The mission runner launches the chosen harness **inside the workspace** using
   a workspace-aware execution layer (host or container).
5. The harness streams JSON events; Core converts these into a unified
   event stream for the UI.

## Execution model (per-workspace)

Core uses a workspace execution layer to spawn processes in the correct
execution context:

- **Host workspace**: process runs directly on the host with the mission working
  directory as `cwd`.
- **Container workspace**: process runs inside the container via
  `systemd-nspawn`. This guarantees that built-in bash (OpenCode `bash` / Claude
  Code `Bash`) executes **inside the workspace**. File creation, git operations,
  and shell commands land in the correct workspace without a host-proxy tool.

## Harnesses

### Pi

- Runs **per workspace** via `sandboxed-node pi-rpc` (driving `pi --mode rpc --session <mission_session.jsonl>`).
- Configuration is written to a per-mission `0700` `PI_CODING_AGENT_DIR`:
  - `models.json` (`0600`) registering the full routable Orb Core catalog against `{proxyBase}/v1` (`apiKey: "SANDBOXED_PROXY_API_KEY"`, never in `argv`).
  - `.pi/skills/<name>/SKILL.md` (native Pi skills with YAML frontmatter; Pi also reads `AGENTS.md` and `CLAUDE.md`).
  - Minimal TypeScript bridge `lean/OrbCore/pi/orb-extension/index.ts` connecting `sandboxed` (Streamable HTTP) and `turbo-lean mcp` (stdio), enabling `grep`/`find`/`ls`, and enforcing `/plan`/`readonly` and `lake build` → `turbo-lean` guardrails.
- See [`docs/harnesses/pi.md`](docs/harnesses/pi.md) and [`docs/spec-cards/pi-harness.md`](docs/spec-cards/pi-harness.md).

### OpenCode

- Runs **per workspace** using the `opencode run` CLI.
- Reads configuration from:
  - `opencode.json` at the workspace root
  - `.opencode/opencode.json`
- Built-in bash is **enabled** in per-workspace configs.

### Claude Code

- Runs **per workspace** using the Claude CLI.
- Configuration is written to each workspace:
  - `.claude/settings.local.json` (MCP servers + permissions)
  - `.claude/skills/<name>/SKILL.md` (native skills with YAML frontmatter)
  - `CLAUDE.md` (general workspace context)
- Auth: when CLIProxyAPI holds a Claude login, the harness is pointed at the
  proxy (`ANTHROPIC_BASE_URL`/`ANTHROPIC_API_KEY`) and no OAuth file is
  written. Otherwise (legacy mode) credentials are copied to the mission's
  `.claude/.credentials.json`. See `docs/CREDENTIAL_OWNERSHIP.md`.
- Built-in `Bash` is **enabled** in the permissions allowlist.

### Codex

- Runs **per workspace** using the Codex CLI/app-server driver.
- Configuration is written to each workspace:
  - `.codex/config.toml` (MCP servers and profile config)
  - `.codex/skills/<name>/SKILL.md` (native skills with YAML frontmatter)
- Auth uses OpenAI API keys or Codex/ChatGPT credentials discovered by the
  backend.

### Consulting another model

- There is no browser/web-UI harness. To get a review or second opinion from
  another model, start an `opencode` mission with
  `model_override=<provider>/<model>` (e.g. `openai/gpt-6-astra`,
  `anthropic/claude-fable-5-2`).

### Antigravity and Grok

- Run **per workspace** using their native CLI backends.
- Antigravity uses `agy`, its execution user's native login, and `agy models`
  for model discovery. Google/OpenCode credentials are not Antigravity credentials.
- Grok uses xAI API keys or the Grok CLI's own login cache.

## Tool policy

- **Built-in bash is the default** for OpenCode and Claude Code.
- Legacy MCP tool namespaces (`workspace_*`, `desktop_*`) are **disabled by
  default** in per-workspace OpenCode configs.
- Desktop/Playwright tools remain available as optional MCPs when needed.

If a mission truly requires MCP tools, re-enable them per workspace or per
backend in configuration. The default is to avoid host-proxy tooling.

## Desktop streaming

- Desktop sessions are Wayland-first: each session runs a compositor whose
  socket lives under the workspace (`.sandboxed-sh/wayland/<display>/`), see
  `src/api/desktop.rs`. Xvfb is only kept as a fallback for legacy sessions.
- Harnesses and MCPs do not get a display unless the mission asks for the
  desktop tools; run such missions on a workspace that has a desktop session.

## Configuration sources

Per-workspace config is generated from three sources:

1. **Library** (git-backed) for skills.
2. **Backend Settings** (UI) for CLI paths or backend-specific overrides.
3. **Workspace Settings** for env vars and per-workspace overrides.

Files written per mission workspace:

- `opencode.json` and `.opencode/opencode.json`
- `.claude/settings.local.json` (for Claude Code)
- `.claude/skills/<name>/SKILL.md` (native Claude Code skills)
- `CLAUDE.md` (general workspace context)
- `.codex/config.toml` and `.codex/skills/<name>/SKILL.md` (for Codex)

## Observability

Core streams structured tool events and text deltas from the harnesses.
The UI receives:

- tool calls/results
- thinking deltas
- final completion

This preserves the UI experience while keeping execution isolated per workspace.

## Resource isolation (cgroups: memory + CPU)

Mission work is CPU/RAM-heavy and bursty (a single mission can spawn dozens of
parallel Lean/proof or contract builds). To keep one mission from starving the
host, the API service, or even its own harness's response streaming, every
mission container/exec runs in a **transient systemd scope** under
`missions.slice` — a cgroup *sibling* of the API service (`system.slice`), not a
child. Two tiers of caps apply:

- **Aggregate (slice level, ops-owned).** `missions.slice` carries a drop-in
  with a `CPUWeight` **lower** than `system.slice` (so missions yield CPU to the
  API tier under contention) plus an aggregate `MemoryHigh`/`MemoryMax` and an
  optional `CPUQuota` ceiling. This is the guarantee that the API → SSE → UI
  path stays responsive no matter how hot the missions get. The API service
  itself runs at a high `CPUWeight` within `system.slice`.
- **Per-mission (scope level, code-owned).** `MissionResourceCaps`
  (`workspace_exec.rs`) emits `MemoryMax/High/SwapMax` and `CPUWeight/CPUQuota`
  on each scope via `systemd-run --property`. Sourced from env with a
  per-workspace override: `MISSION_MEMORY_{MAX,HIGH,SWAP_MAX}` and
  `MISSION_CPU_{WEIGHT,QUOTA}` (see `.env.example`). The Resources panel
  (`POST /api/workspaces/:id/resources`) retunes running scopes live via
  `systemctl set-property --runtime` and persists the override.

Gotchas:
- **The harness CLI and the build it spawns share one scope** (the Bash tool's
  child), so cgroups can't separate harness from build *within* a mission — the
  per-mission `CPUQuota` (capping the mission) and the slice tiering (capping
  missions vs the API) are the real levers, not per-process priority.
- **Emitting a CPU property is what delegates the `cpu` controller into
  `missions.slice`.** Without any CPU property, `missions.slice`
  `cgroup.subtree_control` lacks `cpu` and a per-scope `CPUQuota` is silently
  unenforced. Only memory caps had been shipped, so on prod every slice sat at
  the default `cpu.weight=100` and Lean fan-outs oversubscribed all cores.
- Unset env (default) = no scope wrapping at all, so Docker installs without
  systemd PID 1 stay on the direct path.

## Resource isolation (container `/tmp`)

systemd-nspawn mounts a **tmpfs on `/tmp` inside every container**, sized at 10%
of host RAM (6.3G on a 64G box). Mission scratch — multi-GB audit trees, cert
runs, Ask sandbox copies — therefore lands in *RAM*, priced against the same
budget as the caps above. Setting `SANDBOXED_SH_CONTAINER_TMP_ROOT` backs each
container's `/tmp` with a per-workspace directory on a data disk instead
(`container_tmp.rs`, bound in `start_persistent_container_leader`). Retention for
stale scratch is `SANDBOXED_SH_CONTAINER_TMP_RETENTION_HOURS` (default 72); the
sweep rides the mission-workspace GC cadence.

Gotchas:
- **A full container `/tmp` is silent.** Writes get ENOSPC, but tooling that
  doesn't check leaves 0-byte logs and empty directories — no crash, no alert.
  In the 2026-08-05 incident two containers sat at zero bytes free for ~2 days.
- **It is invisible from the host.** Host-side `containers/<ws>/tmp` is an empty
  shadow of the tmpfs, so `df`, the disk watcher, and the workspace GC all
  report healthy numbers. To inspect it you must enter the namespace via the
  nspawn **child** pid (the nspawn pid itself still shows the host fs):
  `p=$(pgrep -f "systemd-nspawn .*--machine=sandboxed-<ws>-"|head -1); c=$(pgrep -P $p|head -1); nsenter -t $c -m -- df -h /tmp`
- **Raising the tmpfs size is not the fix.** Eleven containers at the default
  already oversubscribe a 62G box; disk-backing it is what buys real margin.
- Takes effect only when a container leader next starts (execs `nsenter` into
  the existing leader), so rollout is per-container as they cycle.
- Unset (default) = stock nspawn tmpfs, so shipping this changes nothing until
  the env is set.

## Operational notes

- **No central OpenCode server needed**: Missions spawn per-workspace CLI
  processes.
- **Compute placement is observable**: Hermes/controllers should call
  `get_compute_fleet` before parallel dispatch. Auto placement preserves idle
  GPU nodes for inference while ordinary CPU/Lean nodes have immediate slots,
  then balances by normalized utilization. Only terminal node/job/head receipts
  prove that work was actually distributed.
- **Projects use one controller mission and one text board.** Send instructions
  through mission messaging; use `read_project_board` / `write_project_board`.
  See `docs/AGENT_CONTROL_PLANE.md`.
- **Dev/prod companion binaries are isolated**: production uses unsuffixed MCP
  and palomactl paths; non-production services use a service suffix (for
  example `assistant-mcp-dev`). A dev deploy must never replace Hermes's
  production connector.
- Agents are loaded from OpenCode built-ins and native `.opencode/agents/*.md` files.
- Per-workspace execution eliminates host-to-container network issues.
- For remote workspaces, SSH execution keeps bash/tooling on the remote host.

## Quick validation

Recommended smoke tests after changes:

1. **Claude Code (isolated)**: create a file and verify it exists inside the
   container workspace directory.
2. **OpenCode (isolated)**: create a file and verify it exists inside the
   container workspace directory.
3. **Codex/Antigravity/Grok (isolated)**: create a file and verify it exists inside
   the container workspace directory.
4. **Claude Code (host)**: create a file in the host workspace.
5. **OpenCode (host)**: create a file in the host workspace.

If files appear in the wrong place, the harness is not running inside the
workspace execution context.

## Formal orchestration and lifecycle kernel

Use [shared behavior](docs/shared-behavior.md) for new changes. Check the
current production callers and generated ABI before relying on the historical
kernel examples below. Older Rust integration paths may no longer be active.

1. **Two-Layer Non-Tautological Specification Architecture (`lean/Orb/Spec.lean`)**:
   - **Layer 0 (`MetaGateSpec`)**: Enforces 4-part non-vacuous tightness (`sound`, `complete`, `posWitness`, `negWitness`) for every boolean admission gate.
   - **Layer I (Universal Algebraic Meta-Specs)** — representative families below; `lean/audit/AuditSpec.lean` checks the complete set:
     1. **`StickyFence` (Irreversible / Monotone Boundary)**: Once a stream or message crosses a commitment boundary (`first_byte_committed`, `durable_run_started`), failover and silent dequeue are permanently disabled (`orb_proxy_step`, `orb_queue_step`, `orb_verify_remote_outbox`, `orb_verify_job_transition`, `orb_admission_step`, `orb_job_ledger_step`).
     2. **`ClockDiscipline` (Independent Monotone Timers & Boot Epochs)**: Heartbeat frames reset only the idle timer and never extend the semantic progress deadline (`orb_stream_deadlines`), provider cooldowns partition transient network faults from account/subscription poison with exponential backoff (`orb_breaker_step`, `orb_account_cooldown_secs`), wake-up arming precedes no-progress stops (`orb_mission_step`), boot-scoped reconciliation fences stale sweeps (`orb_reconcile_step`), and `/proc/<pid>/stat` start-tick verification prevents PID-reuse kills (`orb_proc_liveness_step`).
     3. **`ScopedAuthority` (Capability & Lease Isolation)**: Exclusive writer leases (`orb_verify_writer_reuse`, `orb_verify_lease_mode`, `orb_verify_track_hold`, `orb_verify_repo_disjoint`), constant-time token rotation (`orb_verify_token_rotation`), and zero-oracle cross-mission access control (`orb_access_step`).
     4. **`ConservedResource` (Bounded Capacity & TTL)**: workspace bundle and log sliding-window budgets (`orb_verify_bundle_budget`, `orb_verify_log_window` + `lean_sys_cabi::leansys_verify_log_window`), managed VM admission/reaper bounds (`orb_vm_step`), half-up nanodollar token cost rounding (`orb_cost_cents_step`), and bounded stream repetition detection (`orb_stream_loop_step`).
     5. **`ProjectionStability` (Cross-Client UI Determinism)**: Pure steppers for transcript narration folding (`orb_workfold_step`), task card turn-end state (`orb_taskcard_step`), turn summary & task status settling (`orb_turn_summary_step`), sidebar hierarchy/archive visibility (`orb_sidebar_visibility`), Anthropic unified rate-limit status (`orb_usage_limit_status`), compact relative time (`orb_relative_time_bucket`), incremental SSE transcript patching (`orb_transcript_patch_step` with saturating `satAdd32`; theorem `transcript_patch_step_monotone_absorbing`: deltas never shrink the buffer, `turn_boundary` resets it, unknown event kinds leave the packed state unchanged), and deterministic PR merge-readiness priority (`orb_pr_gate_step`), backed by shared cross-client fixtures in `shared/orb-spec/fixtures/projection-invariants.json`.
   - **Layer II (Mathlib4-Style Corollaries)**: Concrete proofs in `lean/Orb/Spec.lean` reuse the Layer-I Meta-Specs. Check the audit for tightness and avoid duplicating implementation formulas as specifications.
2. **Unboxed Scalar C-ABI Exports (`lean/Orb/Kernel.lean`, `crates/orb-spec` & `src/orb_spec.rs`)**:
   - **Orchestration, Leases & Bounds (10)**: `orb_verify_writer_reuse`, `orb_verify_lease_mode`, `orb_verify_track_hold`, `orb_verify_repo_disjoint`, `orb_verify_remote_outbox`, `orb_verify_job_transition`, `orb_verify_bundle_budget`, `orb_verify_token_rotation`, `orb_verify_log_window`, `orb_mix64_word` (linked in `liborb_spec_cabi.a` alongside the `leansys_*` C-ABI gates and scanners from `lean-sys` exposed via `orb_spec::lean_sys_cabi`).
   - **Proxy, Mission Lifecycle, VM, Admission, Cost, Liveness & Cross-Client Projections (examples)**: `orb_proxy_step` (`src/api/proxy.rs`), `orb_stream_deadlines` (`src/api/proxy.rs`), `orb_breaker_step` (`src/provider_health.rs`), `orb_mission_step` (`src/api/control/host_goal.rs`), `orb_reconcile_step` (`src/api/reconcile.rs`), `orb_queue_step` (`src/api/control/control_queue.rs`), `orb_vm_step` (`src/managed/mod.rs`), `orb_access_step` (`src/api/mission_access.rs`), `orb_workfold_step`, `orb_taskcard_step`, `orb_sidebar_visibility`, `orb_admission_step` (`src/api/control/dispatch_admission.rs`, `src/api/control/disk_admission.rs`), `orb_account_cooldown_secs` (`src/provider_health.rs`), `orb_cost_cents_step` (`src/cost.rs`), `orb_stream_loop_step` (`src/api/runners/stream_guard.rs`), `orb_job_ledger_step` (`src/remote_node/job_ledger.rs`), `orb_proc_liveness_step` (`src/node/runner.rs`), `orb_pr_gate_step` (`src/bin/palomactl.rs`), `orb_turn_summary_step`, `orb_usage_limit_status`, `orb_relative_time_bucket`, `orb_transcript_patch_step`, `orb_attribution_step` (`src/api/usage_attribution.rs`, usage caller attribution, `ScopedAuthority` + `ProjectionStability`), `orb_model_match_step`, `orb_auth_refresh_step`, `orb_privilege_step` + `orb_bunker_step` (`src/api/privilege_broker.rs`, biometric session-scoped privilege grants and Bunker Mode), `orb_deploy_gate_step` (`src/api/system.rs`, production deploy gate).
3. **Fail-Closed Build & Zero-Trust Audit Gate (`crates/orb-spec/build.rs`, `turbo-lean`, `lean-native` & `lean-sys`)**:
   - `crates/orb-spec/build.rs` compiles the verified unboxed C-ABI artifact `shared/orb-spec/cabi/orb_kernel_unboxed.c` directly with `cc -O3 -fPIC` into `liborb_spec_cabi.a` (zero `lean`, `lake`, or `elan` invocation during `cargo build` or Docker image builds), and verifies via `nm` that all `orb_*` and `leansys_*` exports recorded in `shared/orb-spec/kernel_abi.json` are defined (`T`) with `0` undefined runtime symbols. Setting `ORB_VERIFY_LEAN=1` additionally triggers source verification via `turbo-lean build --project-dir lean` (native Rust module DAG builder) or direct `lean` invocation.
   - When modifying `lean/Orb/Kernel.lean`, `lean/Orb/Spec.lean`, or `crates/orb-spec/src/lib.rs`, regenerate the unboxed C artifact via `python3 scripts/gen_orb_kernel_unboxed.py` (which uses `turbo-lean build --project-dir lean` and `lean-sys` at `v4.37.1`), check ABI bindings via `python3 scripts/gen_kernel_bindings.py --check`, and verify `turbo-lean --json audit-spec lean/Orb/Spec.lean` reports `vacuous_specs == 0`, `trivial_specs == 0`, and `horizontal_packing_warnings == []`; use the audit output as the current spec inventory.
   - Conversation scrolling in Orb Desktop (main missions, cloud conversations, and `/btw` side conversations) follows `lean/Orb/Scroll.lean` (follow the bottom when pinned, keep the top-of-viewport anchor otherwise, passive `scrollEvent`s during geometry changes never flip pinning, idempotent anchor correction), compiled into the shared C-ABI / WASM surface (`orb_scroll_policy_gap`, `orb_scroll_policy_correct`, `orb_scroll_policy_step`, and `orb_wire_scroll_slice_step`): `orb/src/mission/scrollPolicy.ts` routes scroll decisions through `orb_kernel.wasm` and is checked against `shared/orb-spec/fixtures/scroll-policy.json`, generated from the Lean definitions by `python3 scripts/gen_scroll_fixtures.py` (`--check` in CI). `pinnedScroll.ts` is the only owner of a conversation's scroll position; other layout code (`VirtualTurns`, `FilePanel` divider drags) queries `scrollKeeper(el)` / `isScrollPinned(el)` instead of moving `scrollTop`.
   - Streaming replies follow `lean/Orb/Stream.lean`: deltas are coalesced to one render per frame without loss, and the Markdown block parser re-parses only the open tail after the committed prefix (the last blank line outside every code fence; proved stable under appends and resumable) with bounded open-tail checkpointing (`orb_stream_bounded_commit_step`, `orb_wire_stream_slice_step` in `orb_kernel.wasm` / `liborb_spec_cabi.a`). Android mirrors block scanning in `OrbStreamText.kt`, checked against `shared/orb-spec/fixtures/stream-commit.json` (`python3 scripts/gen_stream_fixtures.py`, `--check` in CI). Cost specs (§3-4) bound the work: bytes re-parsed per stream = committed length + tails (`incCost_eq`, linear), the parse cache is a text-keyed LRU that evicts only its oldest entry (`OrbTextCache`), at most one render per frame; their counters are checked on Android against `stream-cost.json` (`python3 scripts/gen_stream_cost_fixtures.py`).

## Debugging deployed instances

See **[DEBUGGING.md](DEBUGGING.md)** for service management, logs and
deployment procedures.

## Dev and prod instances

Two Core instances run on `agent-core`: prod (`sandboxed-sh-prod`, `:3000`,
data `/root/.sandboxed-sh`) and dev (`sandboxed-sh-dev`, `:3002`,
`agent-backend-dev.thomas.md`, data `/var/lib/sandboxed-sh-dev`). Their users,
missions, settings and sealed provider keys are separate; the host and the
cloud provider accounts are shared, so dev machines cost real money. Test risky
changes on dev first. The plan to put both on one base configuration, sync
settings between them and give missions a dev pass is
[docs/archive/plans/dev-prod-environments.md](docs/archive/plans/dev-prod-environments.md).

Deploy with `/usr/local/sbin/orb-deploy [--detach] <sha|master> [--dev-only]` on
`agent-core` (`scripts/ops/orb-deploy`): it checks out that exact commit and
installs the binaries CI built and tested for its Git tree (downloaded and
SHA-256 verified by `scripts/orb_release.py fetch`). Only when CI has not
published them (still running, docs-only push, no token) does it build with the
CI-parity Lean command (`orb-core`, `sandboxed-node`, `sandboxed-mcp`) and run
`orb-core-test` and `orb-node-test` itself; `ORB_DEPLOY_BUILD=1` forces that and
`ORB_DEPLOY_SELFTEST=1` re-runs the tests on CI binaries. Wait for the PR's Test
job before deploying a fresh merge. It then installs and health-checks `dev`, runs the dev
canaries (`scripts/ops/orb-deploy-canary`, [docs/operations/deploy-canaries.md](docs/operations/deploy-canaries.md)), stages
the guest `sandboxed-node` release served by Core's `NodeRelease` endpoint, then
promotes `prod` with a backup and automatic rollback; `--detach` runs it as a
transient unit (`journalctl -u orb-deploy`, log `/var/log/orb-deploy.log`).
Fleet nodes automatically pull and verify the new `sandboxed-node` binary and
declarative harness CLI bundle (including `agy`) from Core when idle, with
automatic rollback on crash before first heartbeat (`OrbNode/AutoUpdate.lean`),
and remote harnesses use Core's Streamable HTTP MCP endpoint directly — no
manual per-node SSH rollout is required for routine updates. Missions use
`--dev-only` only. Do not deploy by copying binaries or with a bare
`systemctl restart`.

`orb-monitor` (`scripts/ops/orb-monitor`, every 5 min) checks Core health and
build, proxy error rates, stalled missions, expiring or orphaned VMs, failed
units and long builds, and reports only changes to Paloma's webhook and the
"Orb monitor" mission in the Inbox.
