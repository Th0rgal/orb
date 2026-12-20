# Biometric JIT Privilege Broker, Deploy Gate & Bunker Mode

This document describes Orb's formally verified security subsystems implemented in `crates/orb-spec` (`Lean/OrbSpec/Kernel.lean`), `crates/lean-mesh` (`lean/LeanMesh/Kernel.lean`), `src/api/privilege_broker.rs`, `src/api/bunker.rs`, `src/api/mesh.rs`, `src/bin/orb-privd.rs`, and `src/bin/orb-sudo.rs`.

---

## 1. Biometric JIT Privilege Broker (`/api/privilege/*` & `orb-privd`)

Workers (`sandboxed-node`) run under systemd with `NoNewPrivileges=true` and `ReadOnlyPaths=/usr/local/bin` (`deploy/systemd/orb-node-hardening.conf`). Agents inside missions never hold ambient `sudo` or fleet-wide SSH keys.

When a mission requires root execution on a worker node, a fleet harness update, or temporary SSH access to a protected host:

1. **Request**: The agent calls `POST /api/privilege/request` (or runs `orb-sudo <argv...>`), specifying:
   - `mission_id`, `node_id`, `scope` (`HostCommand`, `HarnessUpdate`, `FleetSsh`, or `DeployProd`),
   - Exact `argv` array (canonicalized and SHA-256 hashed into `argv_sha256`),
   - Requested `ttl_secs` (bounded to `[1, 900]` seconds by `orb_priv_step`),
   - Human-readable `reason`.
2. **Biometric Approval & Cryptographic Verification Boundary**:
   - The request pushes an alert to the Orb iOS / macOS companion app.
   - Approval requires a fresh hardware **Secure Enclave P-256 ECDSA-SHA256 signature** (`always_signed`) over the canonical payload (`ORB_PRIV_V1` domain separator + `request_id`, `mission_id`, `node_id`, `scope`, `argv_sha256`, `ttl_secs`, `nonce`, `expires_at`).
   - **Verifier & Key-Pinning Boundary**: `src/api/privilege_broker.rs` verifies the P-256 signature against the operator's pinned public key (`ORB_OPERATOR_P256_PUBKEY_HEX`) and checks the replay-cache nonce before setting `sig_ok = true` and `nonce_fresh = true`. If `ORB_OPERATOR_P256_PUBKEY_HEX` is unset or signature verification fails, `sig_ok` is `false` and the request fails closed.
   - **Approve all** goes through the shared approval queue (`POST /api/approvals/approve-all`, see [APPROVALS.md](APPROVALS.md)): one device signature over each request's Core digest, every item admitted by the Lean `orb_verify_approval` gate, `root_exec` only with `confirm_critical`. `POST /api/privilege-access/approve-all` (Orb 1.14) is translated into the same call. Each request still takes its own `Approve` transition, audit entry and lease token, and every command its own `orb_privilege_step` admission.
3. **Formal Kernel Gate (`orb_priv_step`)**:
   - `crates/orb-spec` invokes the Lean 4 C-ABI transition `orb_priv_step`, proving:
     - `Pending -> Approved` only if `sig_ok == true`, `nonce_fresh == true`, `ttl_secs in [1, 900]`, and `now_epoch < request_expires_at`.
     - `Approved -> Consumed` (single-use lease) only if `argv_hash_matches == true` and `now_epoch < grant_expires_at`.
     - Terminal states (`Denied`, `Expired`, `Consumed`, `Revoked`) are absorbing (`priv_terminal_absorbing`).
4. **Local Execution (`orb-privd` + `orb-sudo`)**:
   - `orb-privd` listens on `/run/orb-privd.sock` (`0660 root:sandboxed-node`), verifies `SO_PEERCRED` caller UID, re-hashes the requested `argv`, verifies the signed grant against `orb_priv_step`, executes the binary directly via `Command::new(&argv[0]).args(&argv[1..])` (never `sh -c`), and logs an immutable receipt.

5. **Who may ask Core to verify a lease (`POST /api/privilege-access/verify-and-log`)**:
   - An **admin (or legacy unscoped) bearer**, as before. Core takes the `executing_host` it states.
   - **`orb-privd` on a static fleet node**, with that node's own token: the value of `SANDBOXED_NODE_TOKEN` on the node, which Core already holds as `SANDBOXED_REMOTE_NODE_<ID>_TOKEN` to call the node (`authenticateStaticNodeToken?` in `lean/OrbCore/OrbCore/RemoteFleetAndRelay.lean`, constant-time, one unambiguous match). No admin token lives on a worker. The two factors are the node token (which node asks) and the lease (what was approved).
   - For a node caller the authenticated node id is the executing host; the body's `executing_host` is ignored. The request must target `self` or that node, and the lease must name that node, be an `all` lease, or be a `self` lease whose mission Core places on that node (`resolveMissionRemoteNode?`). Scope rank, allowed units, force-command, expiry, revocation and bunker state are checked as for an admin. A lease requested without `target_host` is a `self` lease: request it with the node id when the command runs on a node other than the mission's own.
   - Managed machines are not accepted: their node tokens do not authenticate this route (401).
   - Every decision past authentication is written to `privilege_audit_log`; a node caller is recorded as `executing_host = node:<id>`.
   - `orb-privd` sends the first of `ORB_CORE_API_TOKEN`, `ORB_PRIVD_CORE_TOKEN`, `ORB_API_TOKEN`, `SANDBOXED_SH_TOKEN`, `ORB_NODE_TOKEN`, `SANDBOXED_NODE_TOKEN` it finds; on a worker only the last is set (from `/etc/sandboxed-node.env`). Leave the others unset there.

---

## 2. Cryptographic Production Deploy Gate (`orb_deploy_gate_step`)

Production deployments on `agent-core` (`POST /api/system/deploy`) are protected by `orb_deploy_gate_step`:

- A deployment to `target_environment = "prod"` is permitted if and only if:
  1. The git commit has a verified OpenPGP signature from a trusted fingerprint (`commit_gpg_valid`),
  2. No live writer mission is mid-turn (`!has_live_writers`) unless overridden by a verified P-256 Touch ID `DeployProd` grant (`biometric_override_valid`),
  3. The caller is not executing inside the target service (`!caller_is_self`),
  4. The deploy debounce window has elapsed (`!debounce_active`).

The gate covers the API path used by missions. A root operator on the host deploys with `/usr/local/bin/sandboxed-sh-prod deploy --service sandboxed-sh-prod.service` (same deploy routine, same live-writer/debounce/service refusals, no grant: SSH access is already full trust). That is also the fallback when the approval UI or broker is unavailable.

---

## 3. Bunker Mode Lattice & 180s `dgx-spark` Dead-Man's Switch

Orb's host bunker controller (`src/api/bunker.rs`, `orb_bunker_step`) and `lean-mesh`'s overlay bunker controller (`src/api/mesh.rs`, `leanmesh_bunker_isolate_step`) enforce a monotonic severity lattice:

| Severity Code | `OrbBunkerState` (`orb-spec`) | `BunkerState` (`lean-mesh`) | Behavior |
| :---: | :--- | :--- | :--- |
| **`0`** | `Normal` | `Normal` | Standard operation; all capability-authorized mesh routes and missions active. |
| **`1`** | `SoftQuarantine` | `SoftQuarantine` | Heightened quarantine: blocks worker-to-worker/vault routes (`RetainControlAndOperator`); non-essential external webhooks restricted. |
| **`2`** | `HardLockdown` | `HardLockdown` | Full lockdown: freezes non-essential missions, rotates tokens, and prunes worker WireGuard peers (`PruneComputeWorkers`), keeping only `ControlPlane`, `SovereignVault`, and `OperatorAdmin` peers. |
| **`3`** | *(mapped via mesh)* | `SovereignDeadManTripped` | **Most severe state** (auto-entered when `dgx-spark` dead-man expires): `bunkerAllowsRoute 3 = false` for **all** routes (`PruneAllPeers` + `lockSovereignVault = true`). Recovery back to `Normal` (`0`) requires an authenticated biometric `unbunker` command on `POST /api/mesh/heartbeat` accompanied by a fresh `dgx-spark` signed heartbeat. |

`src/api/mesh.rs` synchronizes the two via `map_orb_bunker_to_mesh` (`Normal -> 0`, `SoftQuarantine -> 1`, `HardLockdown -> 2`) and takes the lattice join (`effective_bunker_state = max(mesh.bunker_state, map_orb_bunker_to_mesh(orb.bunker))`).

### Automatic Triggers
1. **Zero-Noise Canary / Tripwire Alert (`POST /api/bunker/tripwire`)**:
   - Triggered immediately if any internal decoy socket (`127.0.0.1:27017` Mongo, `:5432` Postgres, `:6379` Redis), `.env.production.canary` honeytoken file, or Hindsight canary document is accessed, escalating both `OrbBunkerState` and `lean-mesh` (`canary_tripped = true` $\rightarrow$ `HardLockdown`).
2. **180-Second Sovereign Brain Dead-Man's Switch (`POST /api/mesh/heartbeat`)**:
   - `dgx-spark` (`10.88.0.2`) sends an Ed25519-signed `lean-mesh-heartbeat-v1:` frame every 30 seconds to `10.88.0.1:51889` (`lean-mesh-heartbeat-relay.service`, `scripts/security/lean-mesh-heartbeat-relay`), which relays the signed payload to `127.0.0.1:3000` (prod, required — returns HTTP `502` on failure or rejection) and `127.0.0.1:3002` (dev, best-effort), caching backend JWTs per port for 3600s and refreshing automatically on `401`/`403`.
   - If no valid signed heartbeat is received within **180 seconds** (`sovereignDeadManExpired`), `leanmesh_bunker_isolate_step` automatically transitions the mesh into state **`3` (`SovereignDeadManTripped`)** (`PruneAllPeers` + `lock_sovereign_vault = true`).
   - Forged or unauthenticated heartbeat packets are rejected before updating `last_heartbeat_at` and cannot prematurely trip or reset the dead-man window.

### Vault Mount-Namespace Invariant (`nsenter -t 1 -m`)
- Control-plane and node services hardened with systemd `ReadWritePaths=` (e.g. `95-orb-software.conf` on `sandboxed-sh-prod.service`) run inside a **slave mount namespace** (`propagation: slave`): mounts created in PID 1 propagate *into* the service, whereas mounts created by child processes of the service do **not** propagate back to PID 1 or sibling units (`lean-mesh-heartbeat-relay.service`, `lean-mesh.service`, `sandboxed-sh-dev.service`).
- Consequently, any host vault setup or mount inspection invoked via local `root_exec` (`scripts/security/paloma-vault-setup`) MUST run `mountpoint`, `mkdir`, `rsync`, `chmod`, and `mount` inside PID 1's mount namespace (`nsenter -t 1 -m -- ...`), and dependent units carry `RequiresMountsFor=` drop-ins (`deploy/systemd/10-paloma-vault-mounts.conf` on `agent-core`, `deploy/systemd/10-spark-vault-mounts.conf` on `dgx-spark`) so credential bind-mounts never silently diverge across namespaces.

### Host and mission scope

Both Core verification paths use the same grant scope parser and target check.
A grant issued for one machine cannot authorize another machine solely because
the caller requested self and omitted its execution host. The authenticated
node and the issuing mission must still match. A child requires a separate
grant. A grant can be session-scoped or time-limited, can be revoked early,
and remains subject to the bunker and command checks. The host_admin alias
has exactly the same restrictions as root_exec. PrivdNodeAuthTests covers
a successful admin call, a different mission and a different node.

## Single-host grant duration

A host privilege request can specify 1 through 1,440 minutes. The MCP default
is still 240 minutes. Fleet-wide grants and dev operator grants retain their
240-minute ceiling. Core records the bounded duration before signing. An
approval can shorten the recorded duration and can require session expiry.
It cannot extend that duration or remove a session restriction. Existing
grants do not change. Revocation and expiry stop future commands.

Desktop Mission Settings offers 15 minutes, 1 hour, 4 hours, 8 hours and
24 hours. Both clients display the server duration and support approval and
revocation. The shared privilege-access fixture covers a session-bound day.

### Umbrel sudo

With an explicit Umbrel root_exec lease, a mission can set
`umbrel_sudo: true` on execute_privileged_command. Supply plain argv.
Core checks the existing host and command policy before requesting
UMBREL_ROOT_PASSWORD through the mission's secret policy. Pending approval
stops execution. Retry the original operation after approval.
Core checks the lease and bunker again after lookup. SSH requires a known
host key. Only sudo receives the input pipe. Even if authentication is
skipped, the payload reads EOF. An all-host lease or self target is denied.
Core reserves this name. Direct secret_get and secret_wait delivery is refused even after approval. Recheck deployment state before retrying an approved operation.
