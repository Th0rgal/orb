/-
  OrbCore.ProcessState: the process-wide state `orb-core` creates at startup
  (`0 import Lean`, `0 sorryAx`).

  turbo-lean never caches a root-package module whose file has both `initialize` and a host
  read, nor anything in the package that imports it, so Control, ProviderUsageAndLogin,
  NodeRelease, Managed, ManagedProviderColab, ManagedProviderLeanci and GoogleAiPlanAccounts kept
  100 of OrbCore's modules out of the cache. Their `initialize` declarations live here, unchanged and in
  their original namespaces. Keep this module free of host reads and of file or process types.
-/
import Std.Sync.Mutex
import Std.Data.HashMap
import OrbBin.Json
import OrbNode.ReleaseArtifact
import OrbCore.ManagedProvider
import OrbCore.GoogleAiPlanSignIn

namespace OrbCore.Control

/-- Calls served so far per fault model, so `fault-503x<n>` fails only its first `n` calls. -/
initialize faultUpstreamCalls : IO.Ref (Array (String × Nat)) ← IO.mkRef #[]

/-- Writes Core is answering right now. On `SIGTERM` the server stops accepting and waits for
    these before it closes its stores: a follow-up recorded but not yet dispatched when a deploy
    restarted Core was half-accepted (2 Dec 2026). Reads, streams and the model proxy (`/v1/`)
    are not counted. -/
initialize inFlightWrites : IO.Ref Nat ← IO.mkRef 0

end OrbCore.Control

namespace OrbCore.ProviderUsageAndLogin

initialize legacyAiProvidersJsonMu : Std.Mutex Unit ← Std.Mutex.new ()

end OrbCore.ProviderUsageAndLogin

namespace OrbCore.NodeRelease

initialize releaseBinaryShaCache : OrbNode.AutoUpdate.FileShaCache ← Std.Mutex.new {}

initialize agyVersionCache : OrbNode.AutoUpdate.FileShaCache ← Std.Mutex.new {}

end OrbCore.NodeRelease

namespace OrbCore.ManagedProvider

open OrbBin.Json

/-- lean.ci's rate in milli-cents per vCPU-hour once read (`leanciMilliCentsPerVcpuHour`). -/
initialize leanciRateCache : IO.Ref (Option UInt64) ← IO.mkRef none

abbrev LeanciCapabilityCache := IO.Ref (Array (String × Nat × JVal))

initialize leanciCapabilityCache : LeanciCapabilityCache ← IO.mkRef #[]

abbrev ColabAvailabilityCache := IO.Ref (Option (Nat × JVal × Option JVal × Option JVal))

initialize colabAvailabilityCache : ColabAvailabilityCache ← IO.mkRef none

structure ColabPoolSwrState where
  generation : Nat := 0
  inFlight?  : Option (Nat × Task (Except IO.Error (Result (JVal × Option JVal × Option JVal)))) := none
  deriving Inhabited

/-- Singleflight SWR coordinator for `ColabAvailabilityCache` (`PROV06` pattern). -/
structure ColabPoolSwrHub where
  mu : Std.Mutex ColabPoolSwrState
  deriving Nonempty

def newColabPoolSwrHub : IO ColabPoolSwrHub := do
  return { mu := ← Std.Mutex.new {} }

initialize globalColabPoolSwrHub : ColabPoolSwrHub ← newColabPoolSwrHub

end OrbCore.ManagedProvider

namespace OrbCore.Managed

/-- A spawn waiting in its provider's queue for capacity: since when, how long it has
    waited at its last observation, its bounds, and the provider's position and ETA
    when it reports them. Held only in memory by the process running the wait
    (`ManagedProvisioning.bootstrapAndWait`), which removes it when the wait ends. -/
structure ManagedQueueWait where
  machineId : String
  queuedSinceSec : UInt64
  waitedSecs : UInt64
  maxWaitSecs : UInt64
  fallbackAfterSecs? : Option UInt64 := none
  position? : Option Nat := none
  etaSecs? : Option Nat := none
  deriving Repr, BEq

initialize managedQueueWaits : IO.Ref (Array ManagedQueueWait) ← IO.mkRef #[]

end OrbCore.Managed

namespace OrbCore.GoogleAiPlanAccounts

initialize stateLock : Std.Mutex Unit ← Std.Mutex.new ()

/-- Host imports and exports temporarily own their files even across expiry.
    Access only under stateLock. No new I/O ownership survives restart. -/
initialize hostFileOwners : IO.Ref (Array String) ← IO.mkRef #[]

initialize binaryCache : IO.Ref (Array (String × String × Nat)) ← IO.mkRef #[]

initialize signIns : Std.Mutex (Array SignIn) ← Std.Mutex.new #[]

end OrbCore.GoogleAiPlanAccounts
