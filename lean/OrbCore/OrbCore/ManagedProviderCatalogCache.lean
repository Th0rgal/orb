/-
  OrbCore.ManagedProviderCatalogCache: the managed-provider catalog cache's record and
  constructor, out of `OrbCore.RemoteFleetAndRelay` so `OrbCore.FleetState` can hold the
  process-wide instance (`0 import Lean`).
-/
import Std.Sync.Mutex
import OrbBin.Json
import OrbCore.ManagedProvider
import OrbCore.ProcessState

namespace OrbCore.RemoteFleetAndRelay

open OrbBin.Json

/-- Cached availability & observed catalog fields for one `(dataRoot, provider, secretStamp)` (`PROV06` pattern). -/
structure CachedManagedProviderObservation where
  dataRoot       : String
  provider       : String
  secretStamp    : UInt64 × UInt64
  fetchedMs      : Nat
  availability   : JVal
  observedFields : Array (String × JVal) := #[]
  deriving Inhabited

structure ManagedProviderCatalogCacheState where
  entries     : Array CachedManagedProviderObservation := #[]
  generations : Array (String × Nat) := #[]
  inFlight    : Array (String × Nat × Task (Except IO.Error CachedManagedProviderObservation)) := #[]
  deriving Inhabited

/-- In-memory SWR + singleflight catalog cache (`60s` fresh window, `<15 ms` warm/stale reads,
    deduplicated background `IO.asTask` refresh modeled on `PROV06` `ProviderRuntimeHub`). -/
structure ManagedProviderCatalogCache where
  mu           : Std.Mutex ManagedProviderCatalogCacheState
  freshTtlMs   : Nat := 60000
  nowMs        : IO Nat := IO.monoMsNow
  colabHub     : ManagedProvider.ColabPoolSwrHub := ManagedProvider.globalColabPoolSwrHub
  colabCache   : ManagedProvider.ColabAvailabilityCache := ManagedProvider.colabAvailabilityCache
  transportOv? : Option (String → Option ManagedProvider.Transport) := none
  deriving Nonempty

def newManagedProviderCatalogCache (freshTtlMs : Nat := 60000) (nowMs : IO Nat := IO.monoMsNow)
    (colabHub : ManagedProvider.ColabPoolSwrHub := ManagedProvider.globalColabPoolSwrHub)
    (colabCache : ManagedProvider.ColabAvailabilityCache := ManagedProvider.colabAvailabilityCache)
    (transportOv? : Option (String → Option ManagedProvider.Transport) := none) :
    IO ManagedProviderCatalogCache := do
  return { mu := ← Std.Mutex.new {}, freshTtlMs, nowMs, colabHub, colabCache, transportOv? }

end OrbCore.RemoteFleetAndRelay
