/-
  OrbCore.FleetState: the managed-provider catalog cache `orb-core` creates at startup
  (`0 import Lean`). turbo-lean never caches a root module with both `initialize` and a host
  read, nor its importers; keep this module free of host reads.
-/
import OrbCore.ManagedProviderCatalogCache

namespace OrbCore.RemoteFleetAndRelay

initialize globalManagedProviderCatalogCache : ManagedProviderCatalogCache ←
  newManagedProviderCatalogCache

end OrbCore.RemoteFleetAndRelay
