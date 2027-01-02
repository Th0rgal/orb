/- Read-only Nix builder qualification. No provider registration or rental.
   Core retains the credential and metering rows. A successful preflight
   establishes read access only, never a hard prepaid ceiling. -/
import OrbBin.Json
import Orb.ManagedProviderPolicy

namespace OrbCore.ManagedAttackPreflight

open OrbBin.Json

def vaultName := "ATTACKCOMPUTER_API_KEY"

def reserved (key : String) : Bool :=
  #[vaultName, "ATTACKCOMPUTE_API_KEY", "ATTACK_API_TOKEN"].contains
    key.trimAscii.toString.toUpper

inductive Endpoint where
  | limits
  | credits
  | metering
  deriving BEq, Repr

def Endpoint.path : Endpoint → String
  | .limits => "/limits"
  | .credits => "/credits"
  | .metering => "/metering"

abbrev Read := Endpoint → IO (Option JVal)

/-- Never return a raw JSON subtree or an upstream diagnostic. Reject
    ambiguous envelopes and any wallet value that is not an integer. -/
private def payload (response : Option JVal) : Option JVal := do
  let fields ← (← response).asObj?
  if fields.any (·.1 == "error") then none else
    match (fields.filter (·.1 == "ok")).toList with
    | [(_, value)] => if value.isNull then none else some value
    | _ => none

private def unique (value : JVal) (key : String) : Option JVal := do
  let fields ← value.asObj?
  let [(_, field)] := (fields.filter (·.1 == key)).toList | none
  return field

private def count (value : JVal) (key : String) : Option Nat := do
  let field ← unique value key
  let number ← field.asNat?
  if number > 9007199254740991 then none else some number

private def metric (value : Option Nat) : JVal :=
  (value.map JVal.nat).getD .null

/-- Quota only. The account may have negotiated limits different from the
    public tier. Never infer host availability or architecture from quota. -/
def workerQuota (response : Option JVal) (seconds : Nat) (mib : Nat := 131072) : Option Bool := do
  let account ← payload response
  let limits ← unique account "limits"
  let usage ← unique account "usage"
  let cpus ← count limits "max_cpus_per_sandbox"
  let memory ← count limits "max_memory_mib_per_sandbox"
  let timeout ← count limits "max_timeout_ms"
  let cpuCap ← count limits "max_concurrent_vcpus"
  let memoryCap ← count limits "max_concurrent_memory_mib"
  let slots ← count limits "max_concurrent_sandboxes"
  let cpuBusy ← count usage "running_vcpus"
  let memoryBusy ← count usage "running_memory_mib"
  let running ← count usage "running_sandboxes"
  return seconds > 0 && seconds ≤ 3600 && cpus ≥ 32 && (mib == 65536 || mib == 131072) && memory ≥ mib &&
    timeout ≥ seconds * 1000 && cpuBusy + 32 ≤ cpuCap &&
    memoryBusy + mib ≤ memoryCap && running < slots

def inspect (read : Read) : IO JVal := do
  let response ← read .limits
  let limits := (payload response).getD .null
  let wallet := (payload (← read .credits)).getD .null
  let meter := payload (← read .metering)
  let usage := (unique limits "usage").getD .null
  let running := count usage "running_vcpus"
  let maximum := count ((unique limits "limits").getD .null) "max_concurrent_vcpus"
  let available := count wallet "available"
  let held := count wallet "held"
  let spent := count wallet "spent"
  let meteringReadable := meter.any (fun m => m.asArr?.isSome || m.asObj?.isSome)
  return .obj #[
    ("provider", .str "attackcompute"),
    ("quota_32cpu_64gib_600s", ((workerQuota response 600 65536).map JVal.bool).getD .null),
    ("quota_32cpu_128gib_600s", ((workerQuota response 600).map JVal.bool).getD .null),
    ("running_vcpus", metric running),
    ("max_vcpus", metric maximum),
    ("running_memory_mib", metric (count usage "running_memory_mib")),
    ("running_sandboxes", metric (count usage "running_sandboxes")),
    ("paused_sandboxes", metric (count usage "paused_sandboxes")),
    ("available", metric available),
    ("held", metric held),
    ("spent", metric spent),
    ("metering_readable", .bool meteringReadable),
    ("provisioning_enabled", .bool false)]

/-- A partial response still helps diagnose missing scopes. It must not
    produce a successful command exit. This is not a spending decision. -/
def complete (report : JVal) : Bool :=
  report.fieldBool? "metering_readable" == some true &&
    #["running_vcpus", "max_vcpus", "running_memory_mib", "running_sandboxes",
      "paused_sandboxes", "available", "held", "spent"].all
      (fun name => (count report name).isSome)

/-- Check the same local operator authority as provider sealing before
    acquiring any capability to issue a provider request. -/
def run (owner mission managed : Bool) (acquire : IO (Option Read)) :
    IO (Except String JVal) := do
  unless Orb.ManagedProviderPolicy.maySeal owner mission managed do
    return .error "operator_required"
  try
    let some read ← acquire | return .error "attackcompute_credential_unavailable"
    return .ok (← inspect read)
  catch _ =>
    return .error "attackcompute_preflight_unavailable"

end OrbCore.ManagedAttackPreflight
