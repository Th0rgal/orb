# Full access for a `/btw` agent

A `/btw` agent starts read-only: on Pi it has no shell, no file edits, and so no
network or GitHub, and Core refuses it every mutating tool. When a request needs
more, the agent asks for it and the user answers with one fingerprint.

## Rules

1. **Who can ask.** Only a read-only `/btw` child of an administrator, only for
   itself, and only with a reason. A read-only reviewer, a member's agent or an
   external session cannot use this path. An agent on the user's own computer
   already runs with its normal tools, so it is neither offered nor told about it.
2. **Asking grants nothing.** `request_full_access` records one pending
   `mission_access` request with `scope: "full"`. Asking again returns the same
   request. After a refusal, new requests are refused for 10 minutes.
3. **Only a signed approval upgrades.** Approval uses the same device signature,
   queue and batch route as every other request, and must carry the digest that
   was shown. It is `elevated` risk. A mission that ended cannot be upgraded.
4. **One transaction.** The answer, the mission's `authority_mode` and its next
   turn change together or not at all. Two answers at once count once, and the
   record always matches what the agent can do. The mission's other tags stay, so
   it is the same `/btw` thread. A request whose mission ended, was stopped by the
   user or was deleted
   reads "expired", and resuming that mission does not bring it back. No other mission changes, a copy of the agent starts
   read-only, and secrets and root keep their own approvals.
5. **When it applies.** Orb tools open immediately. The shell and file tools
   belong to the harness process, so they start with the next turn. Core starts
   that turn itself once the current one ends, and also after a refusal. A
   follow-up the user sends after answering replaces that automatic turn; one that
   was already starting without the tools does not.
6. **How long.** Until the user revokes it (Settings → Approvals), which makes the
   mission read-only, closes Orb tools at once, stops the turn that is running
   and refuses one that was already starting with the old tools, including a
   scheduled wake-up (dropped, or run later without the tools). It never stops a
   turn that starts afterwards. It cannot undo what the agent already did: files, pushes, missions and
   machines it started, or anything it left on that computer. Clients do not rotate an upgraded session, since a fresh one starts read-only.
7. **Honest labels.** The request is listed only for clients that send
   `full_access=1`. Clients released before this would show "Read only".

## Where it lives

- Core: `mcpRequestFullAccess`, `decideFullAccess`, `revokeFullAccess?`
  (table `full_access_requests` in the missions DB) in `lean/OrbCore/OrbCore/SecretAndApproval.lean`; tool in `McpGateway.lean`,
  `McpCatalog.lean` and `READONLY_SANDBOXED_TOOLS` (`pi/orb-extension/index.ts`).
- Clients: `orb/src/approvalQueue.ts`, `orb/src/MissionAccessPanel.tsx`,
  `OrbApprovalQueue.kt`, `OrbApprovals.kt`. Labels: `shared/orb-spec/fixtures/approvals.json`.
- Known limits, not specific to this feature: a side agent that runs on Core's own
  host is not confined to read-only tools, and Core lets a read-only mission call
  `secret_get` for its own project.
- Tests: `exerciseFullAccess` (`R16aSecretTests.lean`), the signed routes in
  `R17Tests.lean`, `orb/tests/approval-queue.test.ts`, `orb/tests/btw-agent.test.ts`,
  `OrbApprovalQueueTest.kt`.
