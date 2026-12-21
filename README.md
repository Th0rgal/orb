<p align="center">
  <img src="macos_shell/icons/icon.png" width="96" alt="Orb" />
</p>

<h1 align="center">Orb</h1>

<p align="center">
  <strong>All your AI providers, machines, and agent harnesses in one place.</strong><br/>
  Connect your subscriptions, API keys, and local hardware to your machines, and orchestrate every agent harness from desktop and Android.<br/>
  <sub>Orb clients connect to Core, formerly sandboxed.sh.</sub>
</p>

<p align="center">
  <a href="#get-started">Get started</a> ·
  <a href="docs/README.md">Documentation</a> ·
  <a href="orb/README.md">Desktop</a> ·
  <a href="android_dashboard/README.md">Android</a> ·
  <a href="https://orb.thomas.md">Website</a> ·
  <a href="https://relens.ai/community">Discord</a>
</p>

[![Orb on macOS, following a Verity coding mission](screenshots/orb-desktop.webp)](https://github.com/Th0rgal/orb/releases/tag/showcase-media)

<p align="center">
  <sub>Click the screenshot above to watch the <a href="https://github.com/Th0rgal/orb/releases/tag/showcase-media">rolling showcase tour video</a> (<code>showcase-media</code> release).</sub>
</p>

## Choose where your agent works

| Mode | Where it runs | How you use it |
| --- | --- | --- |
| **Your computer** | A local coding agent on your desktop | Choose **New Agent → This computer**, then a harness and model. Work with your local files and tools. |
| **Your private cloud** | Your own servers and remote machines | Add machines to Core, then select one in Orb. Run agents in the configured host or isolated container workspace. |
| **Cloud agents** | A coordinator or provider-managed assistant | Choose **Cloud agent**, then Hermes, Grok Bot or Cursor Cloud. Continue durable or provider conversations from Orb. |

Use **Claude Code**, **Codex**, **Antigravity**, **OpenCode** or **Grok** for
local and remote work, with live model, effort and cyber-access controls where
supported. Cloud agents have their own connections: **Hermes** binds to durable
coordinator conversations and router chains; **Grok Bot** uses its connected
account; **Cursor Cloud** uses its official API with a repository,
Git reference and model.

![Creating an agent in Orb on macOS](screenshots/orb-setup.webp)

## Pick up the conversation anywhere

Projects organize missions, per-project colors, skills and a synced local
**Context** folder in Finder. Inside a conversation:

- **Follow and steer live runs**: collapsible `Worked — …` tool/thought folds,
  nested subagents and callback reviews, inline prompt editing, and a
  Cursor-style follow-up queue that sends on turn completion or immediately.
- **Ask on the side**: open the docked `/btw` side-agent panel (`⌘⇧J`) to ask
  questions with shared workspace context without interrupting the main turn.
- **Keep long work moving**: schedule durable mission wake-ups, automatically
  resume interrupted runs after restarts, and transfer workspaces across
  machines (preserving symlinks while skipping build artifacts).
- **Rich output**: Markdown, code, tables, LaTeX, quizzes, inline images and
  clickable file links stay readable inside the transcript.

The iOS app is discontinued; use Orb Desktop or Orb Android.

## Bring your subscriptions

Sign in to supported subscription accounts directly from **Providers** in Orb
(desktop and Android) or connect them through **CLIProxyAPI Plus**. You can
authenticate via OAuth, renew tokens, enable or disable individual accounts,
and inspect live plan/quota status; the proxy handles routing and rotation
across eligible accounts while Orb lets you choose the harness and model.

- [CLIProxyAPI Plus — maintained CCS fork](https://github.com/kaitranntt/CLIProxyAPIPlus)
- [CLIProxyAPI — upstream](https://github.com/router-for-me/CLIProxyAPI)
- [Credential ownership and proxy configuration](docs/CREDENTIAL_OWNERSHIP.md)

This routes **model inference** for coding agents. Managed cloud agents use
separate service adapters; connecting a proxy account does not create a
Cursor Cloud API account.

## Get started

> **Try Demo Mode (`orb --demo`)**: Launch Orb offline with zero external network requests using `orb --demo` (or `?demo=1&preset=showcase&freeze=1` in the web client) to explore the Verity proof mission, Providers quota view, and docked `/btw` side panel without configuring a server or API keys.

1. **Run Core.** Follow the [Docker guide](docs/install-docker.md) or
   [native Linux guide](docs/install-native.md). It keeps the project record,
   mission history and remote execution services.
2. **Open Orb.** Build the [desktop client](orb/README.md) or install the
   [Android app](android_dashboard/README.md), then enter your server URL and sign in.
3. **Connect your execution environment.** Set up local harnesses, register
   [remote machines](docs/REMOTE_NODES.md), or connect a cloud-agent account.
   Configure inference providers for the models you want to use.
4. **Create a project and launch an agent.** Choose its execution mode, write
   your task, and keep its conversation and results together.

## Under the hood

**Orb is the client; Core is its backend.**
Desktop is built with SolidJS, a thin native shell (`macos_shell/` on macOS, `lean/OrbDesktop/` Wayland + Vulkan 1.3 + WPE WebKit shell on Linux), and the Lean 4 `orb-locald` daemon; Android uses Jetpack Compose. The Lean 4 backend (`lean/OrbCore/`, `lean/OrbNode/`) owns
projects, missions, event history and remote-node coordination, backed by the
formal Lean 4 decision kernel (`lean/Orb/Kernel.lean`, `lean/Orb/Spec.lean`) for orchestration, proxy and mission lifecycle, and
cross-client projections. The
[ABI manifest](shared/orb-spec/kernel_abi.json) records the exported functions,
and the [kernel audit](lean/audit/AuditSpec.lean) checks the proof boundary.
These guarantees cover the decision kernel, not the entire application.
Cloud adapters observe provider work independently of the client window.

The same control plane is available over MCP for coordinators such as
[Hermes](https://github.com/Th0rgal/hermes-agent). Automation uses the same project
and mission records as Orb.

### Lightweight by default

Orb Desktop avoids bundling Chromium or Node.js, pairing a native shell (`macos_shell/`, `lean/OrbDesktop/` Wayland + Vulkan 1.3 + WPE WebKit shell) with the compiled Lean 4 `orb-locald` daemon and SQLite tail-slice hydration:

| Metric *(ARM64 Linux, Wayland)* | Orb Desktop | Electron Agent IDE *(Antigravity 2.25)* | Difference |
| --- | ---: | ---: | --- |
| **App bundle on disk** | **29 MB** *(12 MB UI + 17 MB native)* | ~493 MB | **17x smaller** |
| **Cold launch RAM (PSS)** | **~250 MB** *(4 procs; `orb-locald`: 18 MB)* | ~801 MB *(10–12 procs)* | **3.2x less RAM** |
| **8-hour active session RAM (PSS)** | **~630 MB** *(`orb-locald`: 35 MB)* | ~1.81 GB | **2.9x less RAM** |
| **Cold launch CPU work** | **1.2 CPU-s** | 3.3 CPU-s | **2.6x less CPU** |
| **2,000-event transcript open** | **12 ms cold / 0.2 ms warm** | — | `198 kB` SQLite tail slice |

[Documentation index](docs/README.md) ·
[Execution architecture](AGENTS.md) ·
[Workspaces](docs/WORKSPACES.md) ·
[MCP and Hermes](docs/HERMES_ORCHESTRATION.md) ·
[Development and troubleshooting](DEBUGGING.md)

## The Verity Lean Stack

`orb` is part of **[The Verity Lean Stack](https://veritylabs.dev/tools)** — an open-source Lean 4 toolchain, runtime, compiler, and verified application ecosystem:

### Core Toolchain & Runtimes

| Repository | Role |
| --- | --- |
| [`Th0rgal/turbo-lean`](https://github.com/Th0rgal/turbo-lean) | Content-addressed incremental Lean 4 build DAG engine, rolling GitHub Release CAS sync (`turbo-lean cache pull` / `push`), shared-RAM CoW Zygote MCP workers, sandboxed `pr-verify` / `ci-verify` with `[verify] protected_paths`, and `audit-spec --proved-runs` / `spec-card` / CPU `fast-check` |
| [`Th0rgal/lean-native`](https://github.com/Th0rgal/lean-native) | Standalone formally verified optimizing compiler backend (`Lean.Compiler.LCNF` → `LNIR0` → `LLVMAst`, `--backend=lnir\|lake-llvm\|hybrid`, offline `lean-native optimize` with `@[csimp]` certs, plus opt-in Metal/CUDA/TPU/MCU targets) |
| [`Th0rgal/lean-sys`](https://github.com/Th0rgal/lean-sys) | Standalone `0 import Lean`, `libleanrt.a`-only verified systems & wire runtime (crash-atomic WAL/CAS/LSM storage, `ShmRing` IPC, zero-copy JSON/JSON-RPC 2.0, HTTP/1.1 Keep-Alive, Landlock sandboxing, and unboxed C-ABI safety gates) |
| [`Th0rgal/lean-ui`](https://github.com/Th0rgal/lean-ui) | Pure Lean 4 GPU-accelerated native UI engine (Wayland, Vulkan 1.3 SDF pipeline, HarfBuzz/FreeType) with `233/233` kernel-checked layout, damage, focus, glyph-atlas, and Shared Verified Widget Kit specifications |

### Verified Compilers, Platforms & Applications

| Repository | Role |
| --- | --- |
| [`Th0rgal/orb`](https://github.com/Th0rgal/orb) *(this repo)* | Multi-agent orchestration platform (`OrbCore`, `OrbNode`, `OrbLocald`) backed by a formal Lean 4 decision kernel (`Orb/Kernel.lean`), native desktop shell, and Jetpack Compose Android client |
| [`lfglabs-dev/verity`](https://github.com/lfglabs-dev/verity) | Formally verified EVM smart-contract compiler and embedded DSL in Lean 4 with Solidity import and differential validation |
| [`Th0rgal/lean-ffmpeg`](https://github.com/Th0rgal/lean-ffmpeg) | Standalone in-process Lean 4 multimedia engine (`lffmpeg` / `LeanAV`) with formally verified demuxing, decoding, filters, and muxing |
| [`Th0rgal/folio-photos`](https://github.com/Th0rgal/folio-photos) + [`Th0rgal/fuji-bridge`](https://github.com/Th0rgal/fuji-bridge) | Sovereign local-first photo library and Fujifilm X-series camera bridge built on `lean-sys`, `lean-ui` desktop shells, and Jetpack Compose Android clients |
| [`Th0rgal/scribe`](https://github.com/Th0rgal/scribe) | Local-first Markdown, LaTeX, and multi-speaker voice notes app with hybrid Lean 4 / `lean-ui` desktop chrome (`ScribeDesktop`), `scribe-locald`, and Android client |
| [`lfglabs-dev/lean-silicon`](https://github.com/lfglabs-dev/lean-silicon) | Traceable Lean 4-to-RTL hardware assurance chain for a physical scalar coprocessor for `leanVM-b` (`LSC-1` and Tiny Tapeout SKY130 `LSC-1µ`) |

---

**Orb** (`orb.thomas.md`) · Powered by Core.

<!-- thin-repo-kit:contributing -->
## Contributing

Pull requests are mechanically triaged into `tier:docs-only`, `tier:mechanical-only` (fast-tracked), and `tier:spec-or-tcb-delta` (30-second Spec Brief + `CODEOWNERS` review):

```bash
turbo-lean cache pull --project-dir lean && turbo-lean pr-verify --project-dir lean
```

See [**`CONTRIBUTING.md`**](CONTRIBUTING.md) for the PR lanes & rules, and [**`ROADMAP.md`**](ROADMAP.md) for active tracks to avoid overlapping and self-contained targets ready to grab.

---

## Sponsors

[![Orb × Infistar (无限星河AI)｜低至官方 0.1 折 · Claude, GPT, Gemini, Grok, DeepSeek & more, one key, up to 99% off](screenshots/infistar-banner.png)](https://www.infistar.cc/register?aff=NN9ELYAL&ref_source=link)

**[Orb × Infistar (无限星河AI)](https://www.infistar.cc/register?aff=NN9ELYAL&ref_source=link)｜低至官方 0.1 折 · Claude, GPT, Gemini, Grok, DeepSeek & more, one key, up to 99% off**

- 💥 低至官方 0.1 折，省 99% / Up to 99% off (from 0.1x official pricing)
- ✅ 100% 官方纯血可验真 / Official upstreams, 100% genuine & verifiable
- ⚡ 上千线路冗余自动切换 / 1,000+ redundant routes with auto failover
- 🧩 200+ 模型、16 品牌一个 Key / 200+ models from 16 brands under one key
- 🏆 100+ 顶级开源项目推荐 / Recommended by 100+ top OSS (up to 100k+ stars)
- 🎯 Run Claude Code, Codex, and OpenCode agents in Orb sandboxes with one unified API key / 在 Orb 沙箱中用一个 Key 统一调用多模型运行编码代理
- 🎁 Orb 用户[专属链接](https://www.infistar.cc/register?aff=NN9ELYAL&ref_source=link)注册直接送 ¥5 / Sign up via [exclusive link](https://www.infistar.cc/register?aff=NN9ELYAL&ref_source=link) for ¥5 free
