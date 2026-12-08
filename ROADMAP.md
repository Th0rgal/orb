<!-- active-globs: lean/OrbDesktop/**, lean/OrbCore/OrbCore/AirVpn* -->
# `orb` Roadmap & Non-Overlapping Contribution Targets

_Layer 2 — 100% Lean 4 Multi-Agent Orchestration, Formal Kernel & Native Clients_

> Architectural & milestone specifications: [`docs/TRUSTWORTHY_SHARED_LEAN_ROADMAP.md`](docs/TRUSTWORTHY_SHARED_LEAN_ROADMAP.md), [`docs/plans/orb-roadmap.md`](docs/plans/orb-roadmap.md).

This file maps **what is actively in flight** (so contributors do not collide with ongoing waves) and **self-contained targets that are safe to grab right now** via the fast-tracked `tier:mechanical-only` PR lane (see [`CONTRIBUTING.md`](CONTRIBUTING.md)).

---

## 1. Active Tracks (In-Flight — Avoid Overlapping Here)

PRs touching the active path globs below are automatically tagged `warn:active-overlap` by `.github/workflows/triage.yml`.

| Active Track | Active Path Globs | Current Scope |
| :--- | :--- | :--- |
| LeanUI/WPE Desktop Shell & AirVPN Session Controls (`#2491`, `#2493`) | `lean/OrbDesktop/**`, `lean/OrbCore/OrbCore/AirVpn*` | WPE scroll inertia ordering, configurable AirVPN session limits, and `lean-ui` v2 widget adoption |

---

## 2. Open & Safe-to-Grab Contribution Targets (`tier:mechanical-only`)

These targets sit outside `[verify] protected_paths` in [`turbo-lean.toml`](turbo-lean.toml), so clean PRs get instant mechanical verification and fast-track review/merge:

| Target | Scope (Outside Protected Paths) | Local Verification | Win Metric |
| :--- | :--- | :--- | :--- |
| **Desktop SolidJS fine-grained rendering & keyboard UX polish** | `orb/src/**`, `orb/tests/**` *(maintain Desktop/Android parity per `AGENTS.md`)* | `cd orb && pnpm test` | Zero unnecessary redraws, no layout jumps, quiet `--focus-border` focus states |
| **Android Jetpack Compose parity & large-text ergonomics** | `android_dashboard/**` | `cd android_dashboard && ./gradlew :app:testDebugUnitTest` | Exact behavior parity against `shared/orb-spec/` fixtures |
| **Lean package proof simplification & harness contract replay tests** | `lean/OrbCore/**`, `lean/OrbLocald/**`, `tests/**` *(outside `Spec*` & `c/**`)* | `turbo-lean --project-dir lean pr-verify` | Smaller proofs & deterministic event-order regression coverage |

### Claim Hygiene (No Permanent Locks)

- Comment on an existing issue (or open a short issue) linking your branch when starting a target.
- **Claims expire automatically after 7 days** without an open draft or ready PR so tasks never stay permanently locked.
