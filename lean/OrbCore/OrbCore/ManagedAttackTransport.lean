/- Internal capabilities. No arbitrary HTTP, shell, destination, credential
   or provider reply crosses the Nix service boundary. -/
import OrbCore.ManagedAttackBroker
import OrbCore.ManagedAttackPreflight

namespace OrbCore.ManagedAttackTransport

open OrbBin.Json OrbCore.ManagedProvider OrbCore.ManagedAttackLease OrbCore.Store

abbrev Resolve := String → IO (Except String String)
abbrev Factory := String → String → Transport

private def acquire (owner mission managed : Bool) (resolve : Resolve)
    (factory : Factory) : IO (Option Transport) := do
  unless Orb.ManagedProviderPolicy.maySeal owner mission managed do return none
  try
    let result : Except String String ← resolve ManagedAttackPreflight.vaultName
    let .ok key := result | return none
    if key.isEmpty || !key.all (fun (c : Char) => decide (33 ≤ c.toNat) && decide (c.toNat ≤ 126)) then return none
    return some (factory "https://app.attackcompute.ai/api/v1" key)
  catch _ => return none

def reads (owner mission managed : Bool) (resolve : Resolve) (factory : Factory) :
    IO (Option ManagedAttackPreflight.Read) := do
  let some http ← acquire owner mission managed resolve factory | return none
  return some fun endpoint => do
    let .ok (200, body) ← http { method := "GET", path := endpoint.path, timeoutMs := 5000 }
      | return none
    return some body

def challenge (nonce : String) : Option JVal := do
  unless nonce.length == 32 && nonce.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f')) do
    failure
  let cmd := "set -eu\nexport LC_ALL=C\n" ++
    "test \"$(uname -s)\" = Linux\ntest \"$(uname -m)\" = aarch64\n" ++
    "test \"$(getconf LONG_BIT)\" = 64\n" ++
    "test \"$(od -An -tx1 -N6 /proc/$$/exe | tr -d '[:space:]')\" = 7f454c460201\n" ++
    "test \"$(od -An -tx1 -j18 -N2 /proc/$$/exe | tr -d '[:space:]')\" = b700\n" ++
    "grep -q '^CPU implementer' /proc/cpuinfo\nprintf '%s\\n' " ++ nonce
  return .obj #[("command", .str cmd), ("timeout_ms", .nat 5000)]

private def unique (fields : Array (String × JVal)) (name : String) : Option JVal := do
  let [(_, value)] := (fields.filter (·.1 == name)).toList | none
  return value

def matchesChallenge (reply : JVal) (nonce : String) : Bool := Id.run do
  let some fields := reply.asObj? | return false
  if fields.any (·.1 == "error") then return false
  let some result := (unique fields "ok").bind JVal.asObj? | return false
  return unique result "exit_code" == some (.nat 0) &&
    unique result "stdout" == some (.str (nonce ++ "\n")) &&
    unique result "stderr" == some (.str "") &&
    unique result "timed_out" == some (.bool false) &&
    unique result "truncated" == some (.bool false)

/-- Account-level veto only. This cannot establish a per-lease total or
    prevent storage retention at the credit wall. Reject unknown schemas. -/
private def grantCapped (http : Transport) : IO Bool := do
  try
    let .ok (200, reply) ← http {
        method := "GET"
        path := "/billing/status"
        timeoutMs := 5000
      } | return false
    let some envelope := reply.asObj? | return false
    if envelope.any (·.1 == "error") then return false
    let some fields := (unique envelope "ok").bind JVal.asObj? | return false
    return unique fields "billing_mode" == some (.str "grant_capped")
  catch _ => return false

private def hasQuota (http : Transport) (seconds mib : Nat) : IO Bool := do
  try
    let .ok (200, reply) ← http {
        method := "GET"
        path := "/limits"
        timeoutMs := 5000
      } | return false
    return ManagedAttackPreflight.workerQuota (some reply) seconds mib == some true
  catch _ => return false

structure Qualification where
  start : Reservation → IO (Except String String)
  probe : String → String → IO Bool
  cleanup : String → IO (Except String Unit)

/-- Server-only qualification. Bind a single authenticated tenant and journal.
    The probe runs while a generation is held. A positive guest result still
    requires independent native host placement evidence before admission. -/
def qualification (owner mission managed : Bool) (resolve : Resolve) (factory : Factory)
    (db : SqliteDb) (clock : IO Nat) (tenant : String)
    (observe : String → IO (Option Activity)) : IO (Option Qualification) := do
  if tenant.trimAscii.isEmpty || tenant.length > 128 then return none
  let some http ← acquire owner mission managed resolve factory | return none
  let query := execParamQuery db
  return some {
    start := fun r => do
      if r.owner != tenant || r.pool != .qualification then return .error "attack_scope_refused"
      unless valid r (← clock) do return .error "attack_claim_refused"
      unless ← grantCapped http do return .error "attack_billing_refused"
      unless ← hasQuota http (r.deadline - r.issued) (r.pool.memoryGiB * 1024) do return .error "attack_quota_refused"
      ManagedAttackBroker.launch db http clock r
    probe := fun request nonce => do
      let some payload := challenge nonce | return false
      let some binding ← lookup query request tenant | return false
      let now ← clock
      let some ticket ← enter query request tenant binding.machine now (now + 10) | return false
      let passed ← try
          let .ok (200, reply) ← http {
              method := "POST"
              path := "/sandboxes/" ++ binding.machine ++ "/exec"
              body := some payload
              timeoutMs := 8000
            } | pure false
          pure (matchesChallenge reply nonce)
        catch _ => pure false
      let some sample ← observe binding.machine | return false
      let doneAt ← clock
      -- Only the independent activity monitor can release the generation.
      unless doneAt >= now do return false
      let released ← leave query request tenant binding.machine ticket doneAt sample
      return released && passed && doneAt < now + 10
    cleanup := fun request => do
      let some binding ← lookup query request tenant | return .error "attack_scope_refused"
      let some sample ← observe binding.machine | return .error "attack_activity_unknown"
      ManagedAttackBroker.deleteIfIdle db http clock request tenant binding.machine sample
  }

end OrbCore.ManagedAttackTransport
