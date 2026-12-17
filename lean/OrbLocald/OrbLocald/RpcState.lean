import Std.Sync.Mutex
import OrbLocald.RpcBase

/-
  OrbLocald.RpcState: the process-wide state orb-locald creates at startup (`0 import Lean`).
  Moved unchanged out of `OrbLocald.Rpc`; keep this module free of host reads and of file or
  process types, so turbo-lean caches it and `OrbLocald.Rpc`.
-/

namespace OrbLocald.Rpc
open OrbBin.Json

initialize sseWakeFds : Std.Mutex (Array (Nat × LeanSys.Posix.Fd)) ← Std.Mutex.new #[]

initialize signerServerMutex : Std.Mutex (Option SignerServerProc) ← Std.Mutex.new none

/-- The token saved for an endpoint, so `orb-locald`'s own Core calls follow a renewal made
    while a long turn runs. Updated with every connection write. -/
initialize latestSessionRef : IO.Ref (String × String) ← IO.mkRef ("", "")

initialize uiPrefsMutex : Std.Mutex Unit ← Std.Mutex.new ()

initialize uiCacheMutex : Std.Mutex Unit ← Std.Mutex.new ()

initialize uiDraftsMutex : Std.Mutex Unit ← Std.Mutex.new ()

initialize uiCacheDbPoolRef : IO.Ref (Array (String × OrbBin.Sqlite.SqliteDb)) ← IO.mkRef #[]

initialize uiDraftsDbPoolRef : IO.Ref (Array (String × OrbBin.Sqlite.SqliteDb)) ← IO.mkRef #[]

initialize sessionRefreshMutex : Std.Mutex Unit ← Std.Mutex.new ()

initialize reattachedSettleHookRef : IO.Ref (IO.Ref LocaldState → String → OrbBin.ClaudeControl.LocalRunState → String → IO Unit) ←
  IO.mkRef (fun _ _ _ _ => pure ())

initialize voiceWorkerMutex : Std.Mutex (Option VoiceWorkerProc) ← Std.Mutex.new none

initialize voiceRecorderMutex : Std.Mutex (Option VoiceRecorderProc) ← Std.Mutex.new none

initialize agentVersionCache : Std.Mutex (Array AgentVersionCacheEntry) ← Std.Mutex.new #[]

/-- Set by `installReattachedSettleHook`; the self-test checks that startup installed it. -/
initialize reattachedSettleHookInstalled : IO.Ref Bool ← IO.mkRef false

initialize clientInboxSyncMutex : Std.Mutex Unit ← Std.Mutex.new ()

initialize clientInboxBackoffRef : IO.Ref (Array (String × UInt64)) ← IO.mkRef #[]

initialize coreHttpTestOverrideRef :
    IO.Ref (Option (String → String → String → JVal → IO (Except String (Nat × ByteArray)))) ←
  IO.mkRef none

initialize postSettleInboxSyncHookRef : IO.Ref (IO.Ref LocaldState → JVal → IO Unit) ←
  IO.mkRef (fun _ _ => pure ())

end OrbLocald.Rpc
