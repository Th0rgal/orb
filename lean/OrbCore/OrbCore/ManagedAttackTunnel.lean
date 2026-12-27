/- One exclusive managed qualification session. The caller authenticates the
   tenant and rechecks placement and worker policy before the private upgrade. -/
import OrbCore.ManagedAttackBootstrap

namespace OrbCore.ManagedAttackTunnel

open OrbCore.ManagedAttackLease

structure Service where
  clock : IO Nat
  ready : String → IO Bool
  observe : String → IO (Option Activity)
  transfer : String → Nat → IO Bool

/-- No machine, URL, port or headers are supplied by the SSH client. The
    transfer callback closes its socket before returning. Ambiguous results
    leave the generation held for independent recovery. -/
def run (query : Query) (svc : Service) (tenant request : String) (finish : Nat) : IO Bool := do
  try
    let some binding ← lookup query request tenant | return false
    let now ← svc.clock
    unless now + 8 < finish && finish ≤ binding.deadline do return false
    let some ticket ← enterVerified query request tenant binding.machine
      ManagedAttackBootstrap.scriptPin now finish | return false
    let ready ← svc.ready binding.machine
    let checked ← svc.clock
    unless now ≤ checked && checked < binding.deadline do return false
    let mut transferred := false
    if ready && checked + 8 < finish then
      let path := s!"/api/v1/sandboxes/{binding.machine}/ports/17432/tunnel"
      transferred ← svc.transfer path finish
      unless transferred do return false
    let some sample ← svc.observe binding.machine | return false
    let completed ← svc.clock
    unless checked ≤ completed do return false
    let released ← leave query request tenant binding.machine ticket completed sample
    return released && transferred && completed < finish
  catch _ => return false

end OrbCore.ManagedAttackTunnel
