/-
  OrbNode.ProcessState: the process-wide state `sandboxed-node` creates at startup
  (`0 import Lean`, `0 sorryAx`).

  turbo-lean never caches a root-package module whose file has both `initialize` and a host
  read, nor anything in the package that imports it. The `initialize` declarations of
  `OrbNode.AutoUpdate`, `OrbNode.Runner` and `OrbNode.Server` therefore live here, unchanged and
  in their original namespaces. Keep this module free of host reads and of file-system types.
-/
import Std.Sync.Mutex
import OrbNode.ReleaseArtifact

namespace OrbNode.AutoUpdate

initialize cliVersionCache : Std.Mutex (UInt64 × Array (String × String)) ←
  Std.Mutex.new (0, #[])

/-- True while a background task refreshes `cliVersionCache`. -/
initialize cliVersionRefreshing : Std.Mutex Bool ← Std.Mutex.new false

/-- Counts invalidations, so a refresh that began before one does not publish after it. -/
initialize cliVersionEpoch : IO.Ref Nat ← IO.mkRef 0

/-- One verified archive SHA and its probed pair, used only to defer a
    repeat download while waiting for matching public staging. -/
initialize pendingCodexStage : IO.Ref (Option (String × String)) ← IO.mkRef none

/-- The last heartbeat problem logged, so a node that cannot reach Core says so once per
    distinct reason (and once when it recovers) instead of every poll, or never. -/
initialize lastHeartbeatProblem : IO.Ref String ← IO.mkRef ""

end OrbNode.AutoUpdate

namespace OrbNode.Runner

initialize systemdExpandEnvCache : IO.Ref (Option Bool) ← IO.mkRef none

initialize binaryShaCache : OrbNode.AutoUpdate.FileShaCache ← Std.Mutex.new {}

end OrbNode.Runner

namespace OrbNode.Server

/-- Serializes Core-driven Antigravity login writes on this node, so overlapping dispatches for the
    same slot (a wake-up and the user's messages) never interleave their writes. -/
initialize antigravityAuthWriteLock : Std.Mutex Unit ← Std.Mutex.new ()

end OrbNode.Server
