# Approvals

Missions and external MCP sessions (local Mac IDE harnesses, `sandboxed-mcp`
CLI, CI, webhooks) ask for things only the user may grant: secret access
(Bitwarden read, write, delete, move), privileged access on a host (`ops_read`,
`service_deploy`, `root_exec`) and read or control access to another mission. These are
three stores (`secret_broker.rs`, `privilege_broker.rs`, `mission_access.rs`)
with one subject identity (`RequesterSubject` in `src/api/approval_flow.rs`)
and one approval model on top (`src/api/approval_queue.rs`).

## The model

Every pending request is an `ApprovalItem`:

| Field | Meaning |
| --- | --- |
| `kind` | `secret`, `privilege` or `mission_access` |
| `id` | the request id in its store |
| `requester_mission_id`, `requester_title` | mission id and title when raised by a mission (`null` for external sessions) |
| `requester_subject`, `requester_label` | structured `RequesterSubject` (`mission` or `external_session`) and display label (`External · <host> (<label>)` or `External · <label>`) |
| `tier` | what it does: `ops_read` / `service_deploy` / `root_exec`, `read` / `write` / `delete` / `move`, `read_mission` / `control_mission` |
| `target` | where: a host, a secret or project, a mission id |
| `risk` | `routine`, `elevated` or `critical` (table in `shared/orb-spec/fixtures/approvals.json`) |
| `digest` | domain-separated SHA-256 over every field that changes what approving grants: `orb-approval-v1` for missions (`{kind}\n{id}\n{mission_id}…`) and `orb-approval-v2` for external sessions (`{kind}\n{id}\n{canonical_subject}…`, pinning `session_id`, `client_kind`, and `SHA-256(trimmed_label + "\n" + trimmed_host)[:16]`). Not the reason. |

`GET /api/approvals/queue` lists them for the signed-in user. The per-kind list
endpoints also carry `digest`, `requester` and `requester_label` on requests.

## Mission-tree secret read grants & `development-identity`

Subagent fan-outs (for example coordinator missions spawning workers on
`auto-managed:boat`) share one logical mission tree:

- **Default `GITHUB_TOKEN` / `GH_TOKEN` for `development-identity` projects:**
  Projects that explicitly include `development-identity` in `projects.skills`
  automatically authorize `GITHUB_TOKEN` and `GH_TOKEN` reads in
  `secret_broker.rs` (`via = "development-identity"`) without exposing any
  other secrets stored in the same Bitwarden project. Delivery to `managed-*`
  workers remains gated by `orb_compute_secret_gate`.
- **Tree-scoped read grants & sibling deduplication:** Concurrent `secret_get` /
  `secret_request` read prompts from sibling subagents sharing a non-fork,
  non-`/btw` `root_mission_id` deduplicate into one pending `ApprovalItem`.
  Approving a secret read request on any mission in the tree grants read access
  to the entire non-fork mission tree (and auto-resolves any covered co-pending
  sibling read requests), while forks (`fork-of:<parent>`) and `/btw` side
  missions never inherit parent secret grants. Secret writes, deletes, and moves
  remain strictly per-actor.

## External MCP sessions & secret CLI

`POST /api/mcp/external-sessions` (device-signed) mints bounded `mcp1.`
sessions without a mission (`role` in `{executor, coordinator}`, never
`operator`), listed via `GET /api/mcp/external-sessions` and revoked via
`DELETE /api/mcp/external-sessions/:id` (cascading revocation across session-scoped
privilege leases, secret grants and mission-access grants). Under Bunker
`SoftQuarantine` new external secret/privilege/mission-access requests and
approvals are blocked; under `HardLockdown` all external `mcp1.` sessions and
renewals are denied.

External callers poll `GET /api/mcp/requests/:kind/:id/wait?timeout_secs=…`
until decided. On a local Mac, `sandboxed-mcp secret get|env|exec` fetches
approved secrets into `0600` files inside a `0700` session-isolated directory
(`session-<session_id>`) without printing secret values.

## Full access for a `/btw` agent

A `mission_access` request with `scope: "full"` (tier `full_access`) turns a read-only
side agent into a full mission. Rules: [specs/btw-full-access.md](specs/btw-full-access.md).
Clients must send `?full_access=1` to `GET /api/approvals/queue` and
`GET /api/mission-access` to see it, because older ones would label it "Read only".

## One admission rule

Every approval, single or batch, of every kind passes the Lean gate
`orb_verify_approval` (`lean/Orb/Kernel.lean`, `approvalMetaGate` in
`Spec.lean`): the request is signed, owned by the approver, pending,
unexpired, unchanged since shown, and either below critical risk or
explicitly confirmed. A batch is admitted only when every item is.
`approval_queue::admit` is the only caller.

A pending secret request expires at its recorded deadline. It then appears as expired in the broker history and leaves the approval queue. Refreshing either view uses the server clock.

## Approve all

`POST /api/approvals/approve-all` (always device-signed through
`/api/approvals/challenge` and `X-Paloma-Approval`):

```json
{ "items": [{ "kind": "privilege", "id": "…", "digest": "…" }], "confirm_critical": false }
```

- One Touch ID / Face ID / BiometricPrompt signs the exact body, so the list,
  each digest and the confirmation are all signed. A request added after the
  challenge is not in the list; one that changed no longer matches its digest.
- Core writes the prompt text: counts per risk (critical first), then each item.
- At most 20 items, no duplicates.
- Critical items (root, secret delete or move) are left out by clients unless
  the approver ticks them, which sets `confirm_critical`.
- Order: every item is checked first; then privilege and mission access are
  each approved all-or-nothing under their store's lock, then secrets under
  the lock that serializes secret approvals. A secret write that Bitwarden
  refuses comes back denied with its error; the rest still apply.
- Each request keeps its own transition, audit entry and (for privilege) lease
  token, and every later command still goes through `orb_privilege_step`.

`POST /api/privilege-access/approve-all` (Orb 1.14 clients) is translated into
the same call.

## Clients

One model and one queue component per platform, with the same names:
`approvalQueue.ts` + `approvalQueueNotices.tsx` (desktop) and
`OrbApprovalQueue.kt` (Android). They label
items from `shared/orb-spec/fixtures/approvals.json` (`labels`, `summaries`),
poll `GET /api/approvals/queue`, approve through `approve-all` (one item is
its own confirmation; a batch includes critical items only when ticked) and
deny through each kind's own route.

Desktop shows every pending approval in one bottom card centred on the
composer and as wide: one request shows its title, who asks, why and what it
unlocks; several show a row each, a summary by risk, and "Approve all", which
waits 1.5 s after the list changes so it never catches a request that just
appeared. The Secrets / Privileged access / Mission access settings sections
keep per-request Allow and Deny.

### Older Core

A Core that predates the queue answers `GET /api/approvals/queue` with 404.
Clients then build the same items from the per-kind lists the earlier
clients used (`/api/privilege-access`, `/api/bitwarden/broker`,
`/api/mission-access`), each list on its own so one failure hides nothing
else, mark them `legacy`, and approve each through its kind's own signed
route with the lifetime it asked for (there is no batch route to sign).
Any other error keeps what is on screen.

