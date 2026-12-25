# Full access for a `/btw` agent

A `/btw` agent starts read-only: on Pi it has no shell, no file edits, and so no
network or GitHub, and Core refuses it every mutating tool. When a request needs
more, the agent asks for it and the user answers with one fingerprint.

## Rules

1. **Who can ask.** Only a read-only mission tagged `side-question`, only for
   itself, and only with a reason. A read-only reviewer or an external session
   cannot use this path.
2. **Asking grants nothing.** `request_full_access` records one pending
   `mission_access` request with `scope: "full"`. Asking again returns the same
   request. After a refusal, new requests are refused for 10 minutes.
3. **Only a signed approval upgrades.** Approval uses the same device signature,
   queue and batch route as every other request. It is `elevated` risk.
4. **What approval does.** Core sets that mission's `authority_mode` to `writer`,
   then records the approval. Its other tags stay, so it is the same `/btw`
   thread. No other mission changes, and secrets and root keep their own approvals.
5. **When it applies.** Orb tools open immediately. The shell and file tools
   belong to the harness process, so they start with the next turn. Core starts
   that turn itself once the current one ends, and also after a refusal. An agent
   on the user's own computer has no Core wake-up, so the call waits up to 25 s
   and the agent calls again.
6. **How long.** Until the user revokes it (Settings → Approvals), which makes the
   mission read-only again from its next turn and closes Orb tools at once.
   Clients do not rotate an upgraded session, since a fresh one starts read-only.
7. **Honest labels.** The request is listed only for clients that send
   `full_access=1`. Clients released before this would show "Read only".

## Where it lives

- Core: `mcpRequestFullAccess`, `decideFullAccess`, `setSideMissionAuthority`
  in `lean/OrbCore/OrbCore/SecretAndApproval.lean`; tool in `McpGateway.lean`,
  `McpCatalog.lean` and `READONLY_SANDBOXED_TOOLS` (`pi/orb-extension/index.ts`).
- Clients: `orb/src/approvalQueue.ts`, `orb/src/MissionAccessPanel.tsx`,
  `OrbApprovalQueue.kt`, `OrbApprovals.kt`. Labels: `shared/orb-spec/fixtures/approvals.json`.
- Tests: `exerciseFullAccess` (`R16aSecretTests.lean`), the signed routes in
  `R17Tests.lean`, `orb/tests/approval-queue.test.ts`, `orb/tests/btw-agent.test.ts`,
  `OrbApprovalQueueTest.kt`.
