# Managed native harnesses

Most native harnesses on fleet nodes and managed VMs live under
`/opt/sandboxed-tools/<harness>/<version>/`, with public commands in `/usr/local/bin`.

## Who installs them: the node itself

Each node's `sandboxed-node` keeps its harnesses current on its own. Its AutoUpdate loop
(`lean/OrbNode/OrbNode/AutoUpdate.lean`) sends a heartbeat to Core's
`/api/node-releases/heartbeat`. Core answers with the release manifest, whose `cli_bundle`
pins each harness: version, official download URL and sha256. Pi, Claude Code, Codex, OpenCode
and Antigravity are all included. CLI updates can run while jobs are active. The node installs
drifted harnesses as its own user, using its local state directory for managed Codex.
Nothing runs as root, and no login credentials are copied.

Requirements on a node:

- `SANDBOXED_NODE_CORE_URL` set in the node unit (for example `http://10.88.0.1:3000` on the
  mesh), and `SANDBOXED_NODE_AUTO_UPDATE` not `0`.
- `/opt/sandboxed-tools` owned by the node's user (`sandboxed-node` on fleet hosts, `orbnode` on
  managed VMs).

To check a node: it appears in Core's `node_update_status.json` with
`auto_update.cli_bundle_version` equal to the manifest's `cli_bundle.version`.

## Codex promotion on fleet nodes

A static node can receive a confined Unix user even for an admin lease.
Both periodic updates and manual bundle sync require a matching public
installation before replacing its private Codex. With neither public path,
keep the existing launcher and report a staging error. An independent
`/usr/local/bin/codex` symlink does not pin a generation. Only a dial-out
single-tenant guest with no public install can promote private bytes alone.
Once a public install exists, its pairing checks apply on both kinds of node.
Never enroll a physical host as a guest. The two static modes below are
for physical x86_64 and aarch64 workers. The script selects the pinned
archive from `uname -m`. They exit before reading guest enrollment state.
A failed first probe leaves an unmanaged PATH installation untouched. An
existing managed directory with missing approval stays closed. When a probed
archive lacks its public pair, the node remembers that archive and pair in
memory and checks staging before downloading again. A new pin or restart
can require another probe. Independent harness updates continue on failure.
Partial progress invalidates version caches and leaves the bundle unsynced.

### Public staging on static workers

Use a reviewed, root-owned copy of `scripts/orb-node-provision.sh` from
the target release. The static modes require root for publication only.
They probe as `sandboxed-node` using `/usr/local/bin/sandboxed-node`
(see [the unit](../deploy/systemd/orb-node.service)). They never enroll,
stop services or change `/usr/local/bin/codex` or `/opt/sandboxed-tools`.
The retired root updater and the admin-only legacy harness updater do
not prepare this public pair.

1. Cordon one worker (`rolling_upgrade_nodes.py --hold-node`) and drain it. Verify the probe-capable node is installed
   using the [fenced rollout procedure](REMOTE_NODES.md#per-node-rollout-lifecycle-and-recovery).
   Keep the worker drained through activation. Staging the first pair
   disables unmanaged PATH fallback, and a legacy private launcher may
   still need an active public default for confined turns.
2. Run `bash orb-node-provision.sh --stage-static-codex` as administrator.
   Check the v2 receipt and both hashes as below. Then run
   `bash orb-node-provision.sh --activate-static-codex`. This rechecks
   the pair and atomically switches `/opt/orb/bin/codex`. Recheck the
   matching private update through AutoUpdate, then verify both shared
   and confined real turns before reopening work.
3. On failure keep the worker cordoned. For rollback reactivate the previous
   approved pins with the corresponding static installer and restore the
   matching private release. Preserve the prior generations. If this is
   the first install and there is no approved fallback, repair and repeat
   the checks before admitting work. Never substitute guest switches.

## Codex on managed x86_64 guests

The private node installer and the public guest installer both run a local
Responses turn without account credentials. The process must return the
challenge as a completed assistant message, finish the turn and exit cleanly.
The private launcher records SHA-256 digests of both `bin/codex` and its
required sibling `bin/codex-code-mode-host`. Confined users run the
same verified bytes from a public directory because the node's state is private.
Core-generated turns opt in to absolute launcher selection. Ordinary shell jobs
keep their existing PATH behavior.

For an existing guest, drain work and install the probe-capable node first.
Ordinary released launchers without probe metadata remain supported. An
experimental single-digest v1 launcher or receipt does not establish helper
integrity. Restage it with v2 before resuming work. A private v1 launcher
reports drift and cannot displace a known rollback during repair. Use the reviewed
copy of the provisioning script as root on that guest. The two modes below
do not stop the daemon or read enrollment credentials.

1. Run `bash orb-node-provision.sh --stage-codex`. This verifies the archive
   and executable pins, stages a root-owned generation at
   `/opt/orb/codex/<codex-sha256>-<host-sha256>` and runs the probe as `orbnode`.
   Confirm the `.orb-probe` receipt reads `orb-codex-probe-v2 <codex-sha256>-<host-sha256>`.
   Repeat staging to repair a missing or changed helper with a verified copy.
   A failed probe leaves the active launcher untouched.
2. Roll the matching private release to a drained canary. Check an actual
   shared and confined turn, including both resolved executable digests.
   Missing or changed managed files block launch immediately and trigger
   drift on a fresh version poll (up to 60 seconds of version caching).
   Existing private generations can still select their matching public copy.
3. Run `bash orb-node-provision.sh --activate-codex` to recheck the candidate
   and switch `/opt/orb/bin/codex`. Verify public-only launches before expanding
   the rollout. A fresh image runs this step during provisioning. A minimal
   guest without system Python 3 can enroll, but must install it and activate
   Codex before taking Codex work.
4. To roll back, drain jobs and use the previous reviewed provisioning script
   with the old approved pins and the same activation command. Restore the
   corresponding private release. Verify turns before admitting work. Keep
   prior public generations while any node launcher or rollback refers to them.

## Private Codex generation lifetime

Keep the node state directory on one host, with one stable Linux boot ID shared by its
installers and jobs. Do not mount it into other hosts or containers with different boot IDs.
A job may need its original helper files even after two more promotions. Each promotion
preserves the current and previous launchers and marks displaced generations under
`<stateDir>/tools/codex`. A later promotion on a different boot may delete marked generations.
If the boot ID cannot be read or validated, automatic cleanup is skipped. Never infer that
an unmarked candidate is unused.

If the private launcher is missing while a private candidate remains, managed
jobs are refused until repair even before the first rollback exists. This also applies
during the first installation or after an interrupted promotion. Finish the
private installation before admitting work. Do not remove candidate directories
to force a public or PATH fallback.

Budget one extracted archive per successful promotion within a boot (over 340 MiB each
for Codex 0.177.3 on x86-64). Failed installation attempts clean their own staging directories.
Long-lived hosts need disk monitoring. For manual cleanup, drain and stop the node and all
jobs, verify both launcher targets, and preserve both.

## Retired: the root updater timers (1 Dec 2026)

`sandboxed-harness-update.timer` and `sandboxed-codex-update.timer` ran
`update-node-harnesses` / `update-node-codex` daily as root. Their units are deleted from
`deploy/`. On uruk they left root-owned version directories in `/opt/sandboxed-tools`, so
AutoUpdate failed every minute with `mkdir /opt/sandboxed-tools/claude/<version>: permission
denied` and the node never received Pi.

Cleanup is automatic:
- Every fenced upgrade by `scripts/rolling_upgrade_nodes.py --apply` (used by
  `orb-deploy --rollout-nodes`) runs `retire_legacy_harness_updater` on the node first. It
  disables both timers and gives `/opt/sandboxed-tools` to the node unit's user.
- Managed-VM provisioning (`scripts/orb-node-provision.sh`) gives the tree to `orbnode`.

`scripts/update-node-harnesses.py` remains only behind orb-privd's admin-only
`update_harness` operation (`orb-update-harness`). It is not scheduled anywhere. It runs as
root, so at the end it hands `/opt/sandboxed-tools` back to the node user (`give_tree_to`,
`--probe-user`, default `sandboxed-node`), and a manual update cannot block AutoUpdate again.

## Production rollout receipt — 22 September 2026

All six physical hosts passed the installed version/help checks above. The
unified daily timer is active everywhere, and the superseded Codex-only timer
is inactive. Gemini is absent from each host's command path.

Inference canaries passed for Claude Code on Core and OpenCode (`kimi/k3`) on
Core, Ashur, Nippur, old-agent and DGX Spark. These are availability probes,
not comparable performance benchmarks. Grok's Core inference remains blocked
on its managed login; successful executable checks do not imply authentication.

Babylon initially timed out. Its configured OVH IPv6 DNS resolver did not
answer, while the same provider's IPv4 resolver did. A persistent
`/etc/systemd/resolved.conf.d/70-sandboxed-reliable-dns.conf` now selects
`DNS=213.186.33.99` and `Domains=~.`; restarting only `systemd-resolved` restored
registry and backend hostname resolution in 0.53–0.60 seconds. Subsequent SSH
artifact transfers were still slow, so DNS alone is not evidence that all of
Babylon's network latency is resolved.

Later TCP observations confirmed substantial retransmissions on Babylon's SSH
and node API connections (for example 47,944 retransmitted bytes of 96,807 sent
on one SSH connection, congestion window down to one segment). Small ICMP
samples also lost all three probes to Core and two of three to Nippur. Ethernet
RX/TX error/drop counters were zero, CPU load was near zero, and the inspected
host firewall contained no matching traffic shaper. Direct IPv4, IPv6 and a
temporary SSH jump through Nippur did not yield a usable artifact transfer.
This establishes a network-path problem, not its provider-side cause. Do not
claim Babylon's runtime readiness from its successful harness install checks.

Babylon was cordoned after the final transfer attempt also stalled without SSH
QoS markings. It had no active or queued work. Core and all other nodes were
healthy and uncordoned; Core API and Hermes were active. Uncordon Babylon only
after a sustained connectivity check and the pending upload-route rollout pass.

On the later 22 September retry, a resumable artifact transfer completed. The
node upload binary was installed, an authenticated Core→Babylon upload passed
byte-exact readback, and Babylon was uncordoned. An Orb OpenCode/K3 mission
(`37010f5b-7418-4805-b429-2fa845cbe48f`) then completed in 28.9 seconds. No host
reboot was required. See `archive/HARNESS_PERFORMANCE_AUDIT.md` for the remaining
network-cause uncertainty; the earlier cordon note is historical.
