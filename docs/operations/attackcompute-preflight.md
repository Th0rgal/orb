# Attack Compute account preflight

This change reserves the Attack Compute API key names for Core. Review any
existing mission that expects those secrets before deploying. The Nix
qualification command uses the single vault entry named
`ATTACKCOMPUTER_API_KEY`. It never accepts a token, provider URL or machine
identifier as an argument.

After CI and operator deployment, run `orb-core attackcompute-preflight`
as the service account in the dev service environment. The caller must own
the configured Core data directory. Mission callers are denied before
credential lookup. The check issues three GETs to the fixed
`https://app.attackcompute.ai/api/v1` origin. It reports account-wide
capacity, integer credit counters and whether metering was readable.
It does not print billing records or account identifiers. The meter
requires `metering:read` and the wallet requires `credits:read`.

Exit code 0 means the three reads returned all expected fields. Zero credits
can pass this read check. Exit code 1 means authorization, lookup, transport
or response validation failed. A partial response uses null for missing or
ambiguous counters. Exit code 2 means invalid arguments.

The command does not create, stop or delete sandboxes. It does not expose
a new general-purpose provider to missions. A successful response proves
neither native placement nor a prepaid spending ceiling. Keep rentals
disabled until quote enforcement, management transport, final per-lease
billing evidence and deletion have been qualified. Continue to rely on
the existing cache and Spark routing.

## Nix launch journal

The internal broker has no live caller. It takes an authenticated transport
rooted at the provider's fixed API origin and a server-issued reservation.
Never deserialize that reservation from an SSH client or mission. The caller
must verify tenant authority, current capacity, an enforceable prepaid ceiling
including residual charges and absolute expiry before invoking the broker.
The relative sandbox timeout alone cannot guarantee that deadline.

Use one durable SQLite journal across both pools and all callers, with no
surrounding transaction. The admission statement commits before the HTTP
request. The service reserves up to two concurrent slots, 30,000 qualification
credits in total and 10,000 production credits per UTC day. Unsettled leases
consume capacity across restarts and day boundaries. A response lost between
POST and machine binding leaves an unresolved claim. Never retry with a new
key to recover that launch. Reconcile against authoritative provider records.
An owner-scoped lookup can recover a bound machine after expiry for cleanup.
It does not prove placement or authorize use of the machine.

Keep service admission off until the operator verifies the sealed transport,
native ARM64 placement, isolated Nix bootstrap and stream, activity-locked
idle deletion, and final machine-specific charges after destruction. An
account balance or rolling hold cannot settle a lease. Record any excess
charge in full and freeze new launches. The generic provider registry and
automatic mission placement remain unchanged.

## Worker cleanup

The broker serializes one session per machine. Call enter before opening any
worker stream and retain the returned generation until a trusted monitor
confirms zero channels, uploads and builds. Call leave with that generation
and a current observation. Never infer quiescence from a disconnected client.
After a crash, reconcile the outstanding generation against the worker before
releasing it. The server must mediate every admission and activity report.

A fresh idle observation permits a drain after 180 seconds or at the hard
deadline. The database fences new sessions before the provider DELETE.
A lost reply, crash during cleanup or unrecognized response leaves that
fence and hold intact. Check provider state and residual charges before
settlement. The deletion acknowledgment fixture uses a boolean success
envelope. Verify its actual shape during provider qualification.

This cumulative patch assumes a fresh journal. An earlier experimental
schema will reject claims. Preserve and reconcile any previous holds before
migration. Never drop a journal to clear a pending launch or drain.

## Scoped transport

The operator account command acquires only a read function. The separate
internal qualification binding selects Core's vault resolver, clock and
fixed-origin HTTP client. It has no exposed CLI or network entry point.
The trusted service supplies a tenant, journal and independent activity
monitor. It must derive the reservation from approved provider evidence.
Only the qualification pool is accepted. Provisioning stays disabled.

The guest challenge accepts a fresh server-generated 128-bit nonce encoded
as lowercase hex. Core constructs the entire shell command and takes the
machine identifier from the tenant's persisted reservation. It checks Linux,
AArch64, ELF class and machine, CPU metadata and the exact returned nonce.
A valid response proves only the observed guest behavior. Require separate
provider placement evidence and secure worker bootstrap before routing builds.
Missing or busy monitoring keeps the exclusive generation held for recovery.

The separate qualification start path checks GET /billing/status with
credits:read before reserving. Only an unambiguous grant_capped billing_mode
under ok can pass. Verify the envelope against a real operator response
before use. Unknown modes, postpaid overage, malformed data and read failures
deny launches. Removing launch eligibility leaves existing cleanup available.
The billing check does not alter account settings or prove final cost,
automatic snapshot suppression or per-sandbox hard limits.

## Worker quota

The read-only report includes `quota_32cpu_64gib_600s` for qualification
and `quota_32cpu_128gib_600s` for production. The qualification binding only
accepts the smaller profile. Both use 32 CPUs without GPU. True means the
account advertised enough CPU, RAM, concurrent slots and timeout for one
additional ten-minute worker when sampled. False means insufficient quota.
Null means incomplete or ambiguous evidence. Neither a true result nor
the command's exit code establishes ARM placement, prepaid-only billing
or host availability. The dashboard exporter omits this diagnostic.

The qualification service reads /limits again after checking billing
and before claiming the reservation. It checks the full requested TTL.
Unknown or insufficient quota refuses the launch. Keep the existing Spark
fallback available. Never change the account plan in response to a refusal.

The public /api/v1/tiers snapshot on 2026-12-20 listed 65,536 MiB per
Scale sandbox despite the pricing page advertising 128 GiB. Frontier
listed 262,144 MiB. Use the actual authenticated account response.

## Installing Nix for qualification

The internal installAttackWorker function has no mission or CLI entry point.
Stage the five reviewed part files from lean.ci prepare_nix_worker.sh and
the reviewed nix_worker_bootstrap.sh under /etc/orb/leanci-bootstrap on
the Core host. Keep this directory operator-owned and immutable to clients.
Each file is bounded and checked against its compiled SHA-256 pin before use.
The transport requires a 200 response with a unique matching path and byte
count inside ok. Confirm this envelope during live provider qualification.

Invoke installation before any separate probe or client session. It checks
independent placement and runs its own guest nonce challenge. Only the first
generation of a qualification lease can acquire the 270-second installation
window. Never use a new request to replay a failed install. A failed transfer
or uncertain completion retains the exclusive generation. Require independent
quiescence before recovery and teardown. A successful install still requires
sandbox configuration and a private worker tunnel before opening admission.

## Tunnel admission

The fresh qualification journal records the installed script digest in the
same transaction that releases generation one. That script pins the worker
archive. Existing experimental journals need explicit migration and review.
Do not assign a digest to pre-existing leases. An unknown digest, wrong
tenant, draining worker, concurrent session or insufficient lease time blocks
the tunnel. A failed transfer leaves the generation reserved for recovery.

The internal runAttackTunnel binding calls Core's verified TLS WebSocket
upgrade for the owned machine at the fixed guest port 17432. It uses a fresh
challenge, retrieves the provider credential inside Core and closes the
session before releasing the journal lock on worker use. The trusted ready
callback must recheck native placement, sandbox policy and the one-use
listener. Pass a dedicated connected client socket to Core, which sets it nonblocking.
The caller closes it after the session. ManagedAttackRelay consumes initial
upgrade bytes, accepts only binary messages up to 1 MiB, reassembles
fragments, handles ping and pong, and masks each outbound frame with fresh
random bytes. Failed entropy, malformed frames, deadline expiry and transport
loss abort the stream without a retry. The relay checks both wall and
monotonic clocks between I/O calls. In-flight TLS calls remain subject to
socket timeouts. Enforce independent worker expiry.

This binding has no production caller. Keep admission disabled pending
the guest daemon, monitor, live TLS relay and full operator verification.
