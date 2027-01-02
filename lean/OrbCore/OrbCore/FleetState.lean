/-
  OrbCore.FleetState: the fleet's process-wide state, which `orb-core` creates at startup
  (`0 import Lean`). turbo-lean never caches a root module with both `initialize` and a host
  read, nor its importers; keep this module free of host reads.
-/
import Std.Sync.Mutex
import OrbCore.ManagedProviderCatalogCache

namespace OrbCore.RemoteFleetAndRelay

initialize globalManagedProviderCatalogCache : ManagedProviderCatalogCache ←
  newManagedProviderCatalogCache

/-- Held from reading to writing `node_heartbeats.json`: the monitor and every fleet view update it. -/
initialize nodeHeartbeatCacheLock : Std.Mutex Unit ← Std.Mutex.new ()

end OrbCore.RemoteFleetAndRelay
