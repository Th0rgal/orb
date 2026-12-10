/-
  OrbBin.PrivdState: the process-wide state `orb-privd` creates at startup (`0 import Lean`).

  Every `initialize` is an elaboration host effect to turbo-lean, and it taints every
  module that imports it from another package unless the module is listed under
  `[host_effects] trust_pure_elab` in `lean/turbo-lean.toml`. That attestation only
  admits a module with no host reads, so the `initialize` declarations of
  `OrbBin.PrivdMain` and `OrbBin.MacTetherNetwork` (which both run processes and read
  files) live here, in their original namespaces. Keep this module free of host reads.
-/
import Std.Sync.Mutex

namespace OrbBin.MacTetherNetwork

initialize networkLock : Std.Mutex Unit ← Std.Mutex.new ()

end OrbBin.MacTetherNetwork

namespace OrbBin.Privd

initialize privdSystemdExpandEnvCache : IO.Ref (Option Bool) ← IO.mkRef none

initialize desktopLeaseLock : Std.Mutex Unit ← Std.Mutex.new ()

end OrbBin.Privd
