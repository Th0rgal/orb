/- Internal Nix-only adapter. No registry entry or route. Only the trusted
   control plane may construct a reservation and provide the scoped transport. -/
import OrbCore.ManagedAttackLease
import OrbCore.ManagedProvider
import OrbCore.Store

namespace OrbCore.ManagedAttackBroker

open OrbCore.ManagedAttackLease OrbCore.ManagedProvider OrbCore.Store

/-- Use a single durable journal for both pools. No user-supplied URLs,
    commands, images, volumes, callbacks or request headers. -/
def launch (db : SqliteDb) (http : Transport) (clock : IO Nat) (r : Reservation) :
    IO (Except String String) :=
  launchOnce (execParamQuery db) clock (fun key payload => do
    let .ok (status, reply) ← http {
        method := "POST"
        path := "/sandboxes"
        idempotencyKey := key
        body := some payload
        timeoutMs := 15000
      } | return none
    if status != 200 && status != 201 then return none
    return some reply) r

/-- A successful DELETE response only acknowledges the request. The lease
    remains fenced and charged until independent terminal reconciliation. -/
def deleteIfIdle (db : SqliteDb) (http : Transport) (clock : IO Nat)
    (request owner machine : String) (sample : Activity) : IO (Except String Unit) := do
  try
    unless ← beginDrain (execParamQuery db) request owner machine (← clock) sample do
      return .error "attack_drain_refused"
    let .ok (200, reply) ← http {
        method := "DELETE"
        path := "/sandboxes/" ++ machine
        timeoutMs := 15000
      } | return .error "attack_delete_uncertain"
    let some fields := reply.asObj? | return .error "attack_delete_uncertain"
    if fields.any (·.1 == "error") then return .error "attack_delete_uncertain"
    let [(_, .bool true)] := (fields.filter (·.1 == "ok")).toList |
      return .error "attack_delete_uncertain"
    return .ok ()
  catch _ => return .error "attack_delete_uncertain"

end OrbCore.ManagedAttackBroker
