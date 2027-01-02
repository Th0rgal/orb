# Specification & Spec Card Index

Categorized index of all behavioral specifications under `docs/specs/` (43 specs) and formal Spec Cards under `docs/spec-cards/` (9 cards), grouped by domain.

## Quick Governance Links

- [Executable State-Machine Obligation Inventory (`SM-01`..`SM-27`)](state-machine-inventory.md)
- [Bug & Regression Ledger](../REGRESSION_LEDGER.md)
- [Formal Audit Summary](../FORMAL_AUDIT.md)
- [Shared Kernel Coverage Registry](../../shared/orb-spec/coverage_registry.json)

## Mission Lifecycle & Recovery

### Specs (`docs/specs/`)

| Spec | Focus |
| --- | --- |
| [agent-schedules.md](agent-schedules.md) | Agent schedules and harness event ingestion |
| [answer-recovery.md](answer-recovery.md) | Recovering the final answer across sparse history and terminal events |
| [confirmed-lineage.md](confirmed-lineage.md) | Confirmed mission versions and transfer lineage |
| [job-and-run-states.md](job-and-run-states.md) | The states of jobs and runs, and the sets queries use |
| [machine-liveness.md](machine-liveness.md) | When a machine counts as online |
| [continuation-drain.md](continuation-drain.md) | Draining continuations of a busy mission |
| [harness-prompt-transport.md](harness-prompt-transport.md) | Harness prompt transport without hitting `MAX_ARG_STRLEN` (`E2BIG`) |
| [harness-transfer-archive.md](harness-transfer-archive.md) | Archiving the source of a harness transfer and reconciling receipts |
| [mission-attachments.md](mission-attachments.md) | Mission attachments |
| [mission-board.md](mission-board.md) | Mission board |
| [mission-dependencies.md](mission-dependencies.md) | Mission dependency wakeups |
| [mission-transfer-ux.md](mission-transfer-ux.md) | Mission transfer UX & startup lifecycle |
| [mission-workspace-purge.md](mission-workspace-purge.md) | Mission workspace lifecycle and reclamation |
| [refused-launch.md](refused-launch.md) | Refused launches |
| [remote-replay-rollback.md](remote-replay-rollback.md) | Remote replay rollback & stranded-pending recovery |
| [send-reconciliation.md](send-reconciliation.md) | Confirming an outgoing message |

### Spec Cards (`docs/spec-cards/`)

| Spec Card | Focus |
| --- | --- |
| [acp-goal-and-framing.md](../spec-cards/acp-goal-and-framing.md) | OpenCode ACP goal continuation & CLI prompt framing |
| [lifecycle-effect-fencing.md](../spec-cards/lifecycle-effect-fencing.md) | Lifecycle effect fencing (`Orb.LifecycleEffectFence` / `OrbCore`) |
| [pi-harness.md](../spec-cards/pi-harness.md) | Pi harness (`Orb.Kernel` / `Orb.Spec` / `OrbCore.Harness`) |

## Proxy & Providers

### Specs (`docs/specs/`)

| Spec | Focus |
| --- | --- |
| [account-vpn.md](account-vpn.md) | Per-account VPN routing |
| [antigravity-model-account-selection.md](antigravity-model-account-selection.md) | Antigravity model-compatible account selection and node profile isolation |
| [fault-upstream.md](fault-upstream.md) | Fault-injection upstream for dev canaries and tests |
| [mission-model-switching.md](mission-model-switching.md) | Live & settled mission model switching |
| [proxy-precommit-clock-discipline.md](proxy-precommit-clock-discipline.md) | Proxy pre-commit clock discipline & harness header timeout hierarchy |
| [subscription-cyber-access.md](subscription-cyber-access.md) | Subscription cyber access (Daybreak, CVP) |
| [typed-errors.md](typed-errors.md) | Typed errors: transient or permanent classification |
| [usage-attribution.md](usage-attribution.md) | Usage attribution |

### Spec Cards (`docs/spec-cards/`)

| Spec Card | Focus |
| --- | --- |
| [account-verification-action.md](../spec-cards/account-verification-action.md) | "Verify with Google" action on a failed turn |
| [launch-admission.md](../spec-cards/launch-admission.md) | Launch admission (`Orb.LaunchAdmission` / `OrbCore.LaunchAdmission`) |
| [provider-cooldown-and-epochs.md](../spec-cards/provider-cooldown-and-epochs.md) | Provider cooldowns, epochs, pin isolation & member governance |

## Desktop & Client Projection

### Specs (`docs/specs/`)

| Spec | Focus |
| --- | --- |
| [btw-full-access.md](btw-full-access.md) | A read-only `/btw` agent asking to become a full mission |
| [client-persistence.md](client-persistence.md) | Client persistence: optimistic state never reaches disk |
| [conversation-search.md](conversation-search.md) | Global conversation search (Core SQLite FTS5 + desktop) |
| [file-source-revisions.md](file-source-revisions.md) | File source revisions |
| [inbox-and-summaries.md](inbox-and-summaries.md) | Inbox & Summaries settings and token-saving policy |
| [leanui-vulkan-swapchain.md](leanui-vulkan-swapchain.md) | LeanUI Vulkan 1.3 swapchain & instanced GPU SDF renderer |
| [mission-stats.md](mission-stats.md) | Mission spend statistics |
| [poor-network-transport.md](poor-network-transport.md) | Poor-network transport, priority scheduling & local-first continuity |
| [side-questions.md](side-questions.md) | Side question (`/btw`) client state & reconciliation |
| [transcript-monotonicity.md](transcript-monotonicity.md) | Monotonic transcript join-semilattice, 1-RTT `/open` wire contract & two-tier streaming |
| [version-skew.md](version-skew.md) | Version skew detection across desktop and Android |

### Spec Cards (`docs/spec-cards/`)

| Spec Card | Focus |
| --- | --- |
| [client-projection-merge.md](../spec-cards/client-projection-merge.md) | `OrbClient.Spec` client projection & merge |
| [locald-boot-reconcile.md](../spec-cards/locald-boot-reconcile.md) | `OrbLocald.Spec.{reconcileOriginOnBoot, applyCoreSettleToOrigin}` |

## Remote Nodes & Managed Compute

### Specs (`docs/specs/`)

| Spec | Focus |
| --- | --- |
| [fast-memory-and-remote-skill-delivery.md](fast-memory-and-remote-skill-delivery.md) | Governed memory MCP broker, remote skill archive retention & cloud handoff |
| [fleet-storage-admission.md](fleet-storage-admission.md) | Fleet storage admission and reporting |
| [managed-colab-accounts.md](managed-colab-accounts.md) | Colab accounts in Configure |
| [managed-vm-lifecycle.md](managed-vm-lifecycle.md) | Managed VM lifecycle |
| [node-storage-lifecycle.md](node-storage-lifecycle.md) | Worker storage lifecycle |
| [remote-skill-bundle-transport.md](remote-skill-bundle-transport.md) | Remote skill bundle transport |

## Security & Approvals

### Specs (`docs/specs/`)

| Spec | Focus |
| --- | --- |
| [async-user-decisions.md](async-user-decisions.md) | Async user decisions (`request_user_decision`) |
| [per-user-skill-library.md](per-user-skill-library.md) | Per-user skill libraries |
| [session-refresh.md](session-refresh.md) | Session refresh |

### Spec Cards (`docs/spec-cards/`)

| Spec Card | Focus |
| --- | --- |
| [per-user-skill-library.md](../spec-cards/per-user-skill-library.md) | Per-user Library scope |

## Build & Formal Audit

### Specs & Artifacts

| Artifact | Focus |
| --- | --- |
| [state-machine-inventory.md](state-machine-inventory.md) | Executable state-machine obligation inventory (`SM-01`..`SM-27`) |
| [../REGRESSION_LEDGER.md](../REGRESSION_LEDGER.md) | Verified regression ledger linking symptoms, causes, specs, and tests |
| [../FORMAL_AUDIT.md](../FORMAL_AUDIT.md) | Formal specification audit summary and rules |
| [../../shared/orb-spec/coverage_registry.json](../../shared/orb-spec/coverage_registry.json) | Machine-checked kernel coverage registry |
