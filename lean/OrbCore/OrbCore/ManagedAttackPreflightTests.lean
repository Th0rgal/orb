import OrbCore.ManagedAttackPreflight

namespace OrbCore.ManagedAttackPreflightTests

open OrbBin.Json OrbCore.ManagedAttackPreflight

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError ("Attack Compute preflight: " ++ label))

def run : IO Unit := do
  for key in #[" attackcomputer_api_key ", "ATTACKCOMPUTE_API_KEY", "ATTACK_API_TOKEN"] do
    check (reserved key) "unreserved provider credential"
  check (!reserved "GITHUB_TOKEN") "unrelated secret"
  let calls ← IO.mkRef (#[] : Array Endpoint)
  let opened ← IO.mkRef false
  let acquire : IO (Option Read) := do
    opened.set true
    return some fun endpoint => do
      calls.modify (·.push endpoint)
      let value : JVal := match endpoint with
        | .limits => .obj #[("limits", .obj #[("max_concurrent_vcpus", .nat 64)]),
            ("usage", .obj #[("running_vcpus", .nat 0)])]
        | .credits => .obj #[("available", .nat 2100), ("spent", .str "private"),
            ("held", .nat 1), ("held", .nat 2)]
        | .metering => .arr #[.obj #[("customer", .str "private")]]
      return some (.obj #[("ok", value)])
  for (owner, mission, managed) in #[(false, false, false), (true, true, false), (true, false, true)] do
    let result ← ManagedAttackPreflight.run owner mission managed acquire
    check (!result.isOk && !(← opened.get)) "authority before vault lookup"
  let .ok report ← ManagedAttackPreflight.run true false false acquire
    | throw (IO.userError "operator preflight failed")
  check ((← calls.get) == #[.limits, .credits, .metering]) "read-only scope"
  check (report.fieldNat? "running_vcpus" == some 0 && report.fieldNat? "available" == some 2100 &&
    report.fieldNat? "max_vcpus" == some 64) "known account counters"
  check (report.fieldBool? "metering_readable" == some true &&
    report.fieldBool? "provisioning_enabled" == some false) "read access cannot enable rentals"
  check ((report.fieldOrNull "held").isNull && !(renderCompact report).contains "private")
    "ambiguous and private fields withheld"
  check (!complete report) "partial response failed closed"
  let valid ← inspect fun endpoint => do
    let body : JVal := match endpoint with
      | .limits => .obj #[("limits", .obj #[("max_concurrent_vcpus", .nat 64)]),
          ("usage", .obj #[("running_vcpus", .nat 0), ("running_memory_mib", .nat 0),
            ("running_sandboxes", .nat 0), ("paused_sandboxes", .nat 0)])]
      | .credits => .obj #[("available", .nat 0), ("held", .nat 0), ("spent", .nat 0)]
      | .metering => .arr #[]
    return some (.obj #[("ok", body)])
  check (complete valid && valid.fieldBool? "provisioning_enabled" == some false)
    "read access with zero credits"
  let ambiguous ← inspect fun _ => pure (some (.obj #[("ok", .arr #[]), ("ok", .arr #[])]))
  check (ambiguous.fieldBool? "metering_readable" == some false) "ambiguous envelope"
  let missing ← inspect (fun _ => pure none)
  check ((missing.fieldOrNull "available").isNull &&
    missing.fieldBool? "metering_readable" == some false) "missing data is not zero"
  let failed ← ManagedAttackPreflight.run true false false (throw (IO.userError "private"))
  let .error message := failed | throw (IO.userError "failed lookup succeeded")
  check (message == "attackcompute_preflight_unavailable") "fixed diagnostic"

end OrbCore.ManagedAttackPreflightTests
