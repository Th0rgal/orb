# Fleet storage admission and reporting

See [worker storage lifecycle](node-storage-lifecycle.md) for scratch ownership and reclamation.

1. A static fleet heartbeat carries actual available bytes and the sum of
   active job reservations separately. A lost job can retry in the same
   worker epoch, so its commitment stays live. A prior-epoch lost job can
   no longer launch and releases its estimate without authorizing scratch
   removal. The node
   computes admission from live filesystem statistics and the same job ledger
   that inserts the queued job. No independent reservation counter can drift.
2. Core forwards explicit mission estimates in GiB (1–512). The default for
   remote mission turns is 2 GiB. Direct Lean build jobs without an estimate
   reserve 15 GiB. Worker admission rounds requested bytes up to whole GiB
   and honors the largest supplied estimate, regardless of field location.
   Synchronous commands and host programs outside Orb are not reserved.
   This is a conservative budget, not a filesystem quota.
3. For automatic placement, Core evaluates `nodeDiskAdmissionStep` with
   the larger of the worker floor and one eighth of the volume capped at
   20 GiB (20 GiB when total size is unknown). The forecast subtracts all
   current reservations plus the requested estimate. When load is equal,
   prefer comfortable space over unknown space, then a soft-pressure node.
   The API monitor refreshes the sample even with no fleet tab open.
   Core uses the larger of accepted job budgets and observed worker
   commitments, plus submissions in flight. A known disk sample older
   than 90 seconds pauses automatic placement until the next report.
   Older workers without disk measurements retain legacy eligibility,
   subject to the live worker check.
   An explicitly selected node still enforces its configured floor.
4. The fleet view exposes the default-turn admission decision, minimum
   free space, reserved bytes and optional scratch sweep telemetry. Existing
   nodes without sweep telemetry show no invented cleanup figure. Offline
   rows retain hardware size only. Both clients replay the same fixture in
   `shared/orb-spec/fixtures/auto-node-selection.json`.
5. Regression trace on a volume with 30 GiB free and a 20 GiB floor:
   an 8 GiB pending reservation admits a 2 GiB job exactly. One byte less
   free refuses that request. Once the first job terminates its reservation
   disappears. `OrbNode.SelfTest`, `AutoPlacementTests` and
   `NodeLivenessTests` exercise the ledger, placement and cache boundaries.

## Operations

The existing worker cache timer handles settled mission build caches.
For a dedicated Nix builder with a standard multi-user Nix installation,
install `deploy/systemd/orb-nix-store-gc.{service,timer}` into
`/etc/systemd/system/` and enable only the timer. It samples the filesystem
hosting /nix/store every twelve hours. At 75% usage or above, it asks Nix
to reclaim up to 64 GiB of unreferenced paths. It leaves generations and
GC roots intact. Check `journalctl -u orb-nix-store-gc.service` for actual
reclamation. Disable the timer to stop scheduled collection.

Paloma's independent disk sentinel gives a first warning with at least
100 GiB free one additional sample for recovery. Critical and emergency
alerts remain immediate. Under 5 GiB is critical and under 1 GiB is an
emergency even on small volumes. Stateless checks never defer an alert.
