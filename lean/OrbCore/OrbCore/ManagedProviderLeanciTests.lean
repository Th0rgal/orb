import OrbCore.ManagedProviderRegistry
import OrbCore.Managed

namespace OrbCore.ManagedProviderLeanciTests

open OrbCore.ManagedProvider OrbBin.Json

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"lean.ci provider contract: {label}")

private def capabilities (engines vcpus bootVcpus bootMemory launchable : Nat) (reason : JVal := .null) : JVal := .obj #[
  ("largest_bootable_memory_mib", .nat bootMemory),
  ("pool", .obj #[("online_engines", .nat engines)]),
  ("effective", .obj #[("schedulable_vcpus", .nat vcpus),
    ("schedulable_memory_mib", .nat 323796),
    ("largest_bootable_vm", .obj #[("vcpus", .nat bootVcpus), ("memory_mib", .nat bootMemory)])]),
  ("profiles", .arr (leanciProfiles.map fun profile => .obj #[("runner_label", .str profile.runnerLabel),
    ("default_memory_mib", .nat (profile.size.ramGb * 1024)),
    ("max_launchable_now", .nat launchable), ("blocking_reason", reason)]))]

/-- Mock transport that rejects what the real API rejects: POST file uploads,
    string exec commands, unknown labels and non-`lean-*` names. No sockets. -/
def run : IO Unit := do
  let requests ← IO.mkRef (#[] : Array Request)
  let caps ← IO.mkRef (capabilities 3 96 32 107520 4)
  let clock ← IO.mkRef (0 : Nat)
  let cache ← IO.mkRef #[]
  let transport : Transport := fun req => do
    requests.modify (·.push req)
    let body := req.body.getD .null
    if req.method == "GET" && req.path.startsWith "/vms/capabilities" then return .ok (200, ← caps.get)
    if req.method == "POST" && req.path == "/vms" then
      -- Like the server: an unknown label or a missing one is refused; TTL is bounded.
      let label := (body.fieldStr? "runner_label").getD ""
      if !(label.startsWith "lean-" && label.endsWith "vcpu-ubuntu-2604") then return .ok (422, .null)
      if ((body.fieldUInt64? "ttl_secs").getD 0) < 60 then return .ok (400, .null)
      return .ok (202, .obj #[("vm", .obj #[("id", .str "11111111-2222-3333-4444-555555555555"),
        ("name", (body.field? "name").getD .null), ("status", .str "queued")])])
    if req.method == "GET" && req.path == "/vms" then
      return .ok (200, .obj #[("vms", .arr #[.obj #[("id", .str "aaaaaaaa-0000-4000-8000-000000000001"), ("name", .str "orb-managed-a"), ("status", .str "running")]])])
    if req.method == "GET" && req.path == "/vms/snapshots" then
      return .ok (200, .obj #[("snapshots", .arr #[
        .obj #[("id", .str "bbbbbbbb-0000-4000-8000-000000000002"), ("label", .str "warm"), ("status", .str "failed")],
        .obj #[("id", .str "bbbbbbbb-0000-4000-8000-000000000001"), ("label", .str "warm"), ("status", .str "ready"), ("size_bytes", .nat 4096)]])])
    if req.method == "DELETE" && (req.path == "/vms/snapshots/bbbbbbbb-0000-4000-8000-000000000001" || req.path == "/vms/snapshots/bbbbbbbb-0000-4000-8000-000000000002") then return .ok (204, .null)
    if req.method == "GET" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001" then
      return .ok (200, .obj #[("vm", .obj #[("id", .str "aaaaaaaa-0000-4000-8000-000000000001"), ("status", .str "running")])])
    if req.method == "DELETE" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001" then return .ok (204, .null)
    if req.method == "DELETE" && req.path == "/vms/bbbbbbbb-0000-4000-8000-000000000001" then return .ok (404, .null)
    if req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/files" then
      -- The real route is PUT with base64 content; a POST or plain `content` is rejected.
      if req.method != "PUT" then return .ok (405, .null)
      if (body.fieldStr? "content_b64").isNone || (body.fieldStr? "path").isNone then return .ok (422, .null)
      return .ok (200, .obj #[("ok", .bool true)])
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/exec" then
      if (body.fieldArr? "command").isNone then return .ok (422, .null)
      return .ok (200, .obj #[("ok", .bool true), ("exit_code", .nat 0)])
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000002/exec" then
      return .ok (200, .obj #[("ok", .bool false), ("error", .str "guest unreachable")])
    -- A VM that is not running answers 409 to exec, files and snapshots.
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000003/exec" then return .ok (409, .null)
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/snapshots" then
      return .ok (201, .obj #[("snapshot", .obj #[("id", .str "bbbbbbbb-0000-4000-8000-000000000001")])])
    return .ok (404, .null)
  let provider := leanci transport cache clock.get

  let some entry := declaration? "leanci" | throw (IO.userError "leanci missing from registry")
  check (entry.secretName == "LEANCI_API_KEY" && entry.defaultApiBase == "https://api.lean.ci/v1" &&
    entry.readinessDeadlineSecs == 480 && !entry.supportsStopResume && entry.supportsSnapshots &&
    !entry.supportsExtend && entry.sizes.size == 8) "declaration"
  check ((declaration? "retired-provider").isNone && (leanciProfile? "retired-profile").isNone) "unknown names rejected"
  -- lean.ci is priced at its OVH engine cost per vCPU-hour, so its machines compare with Boat's.
  check (leanciMilliCentsPerVcpuHourOf none == 835 && leanciMilliCentsPerVcpuHourOf (some "0.835") == 835 &&
    leanciMilliCentsPerVcpuHourOf (some " 1.2 ") == 1200 && leanciMilliCentsPerVcpuHourOf (some "2") == 2000 &&
    leanciMilliCentsPerVcpuHourOf (some ".5") == 500 && leanciMilliCentsPerVcpuHourOf (some "0") == 0 &&
    leanciMilliCentsPerVcpuHourOf (some "0.0001") == 835 && leanciMilliCentsPerVcpuHourOf (some "abc") == 835 &&
    leanciMilliCentsPerVcpuHourOf (some "-1") == 835 && leanciMilliCentsPerVcpuHourOf (some "") == 835 &&
    leanciMilliCentsPerVcpuHourOf (some "1.2.3") == 835)
    "the vCPU-hour rate reads cents with up to three decimals; anything else keeps the OVH default"
  check (((leanciProfilesAt 835).filter (·.arch == "x86_64")).map (·.size.milliCentsPerHour) == #[1670, 3340, 6680, 13360, 20040, 26720] &&
    ((leanciProfilesAt 0).filter (·.arch == "x86_64")).all (·.size.milliCentsPerHour == 0) &&
    ((leanciProfilesAt 835).filter (·.arch == "x86_64")).all (fun p => p.size.milliCentsPerHour == p.size.cpu.toUInt64 * 835) &&
    leanciProfiles.map (·.size) == (leanciProfilesAt leanciDefaultMilliCentsPerVcpuHour).map (·.size))
    "every OVH size costs its vCPUs times the rate; rate 0 is free"
  -- Boat's list price is 0.9 cents per vCPU-hour; the default lean.ci OVH rate sits just under it.
  check (((leanciProfilesAt 835).filter (·.arch == "x86_64")).all (fun p => p.size.milliCentsPerHour ≤ p.size.cpu.toUInt64 * 900)) "comparable with Boat"
  -- The configured rate is read once and kept; it is what the environment says.
  let configured ← leanciMilliCentsPerVcpuHour
  check (configured == leanciMilliCentsPerVcpuHourOf (← IO.getEnv "SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR") &&
    (← leanciMilliCentsPerVcpuHour) == configured) "the lean.ci rate comes from the environment, read once"
  let ovhSizes := entry.sizes.filter (fun s => !s.name.startsWith "arm64-")
  check (((leanciDeclarationAt 1000).sizes.filter (fun s => !s.name.startsWith "arm64-")).all (fun size => size.milliCentsPerHour == size.cpu.toUInt64 * 1000) &&
    ((leanciDeclarationAt 1000).quoteCents "small" 60).toOption == some ((2 * 1000 * 60 + 59999) / 60000) &&
    (leanciQuoteCents "small" 60 1000).toOption == some ((2 * 1000 * 60 + 59999) / 60000) &&
    ((leanciCatalogProfiles .null 1000).all (fun (p, _) => p.arch == "aarch64" || p.size.milliCentsPerHour == p.size.cpu.toUInt64 * 1000)))
    "a configured rate prices the OVH declaration, quotes and catalog"
  let rate := leanciDefaultMilliCentsPerVcpuHour
  let expectQuote (cpu ttl : UInt64) : UInt64 := (cpu * rate * ttl + 59999) / 60000
  check (ovhSizes.all (fun size => size.milliCentsPerHour == size.cpu.toUInt64 * rate) &&
    (leanciProfiles.filter (·.arch == "x86_64")).all (fun p => (quote "leanci" p.size.name 720).toOption == some (expectQuote p.size.cpu.toUInt64 720)) &&
    (quote "leanci" "arm64-large" 720).toOption == some 0 &&
    (quote "leanci" "arm64-2xlarge" 720).toOption == some 0 &&
    !(quote "leanci" "arm64-large" 721).isOk &&
    -- Free whatever the OVH rate is: the Attack Compute credits are granted.
    ((leanciProfilesAt 1000).filter (·.arch == "aarch64")).map (·.size.milliCentsPerHour) == #[0, 0] &&
    (quote "leanci" "small" 60).toOption == some (expectQuote 2 60) &&
    (quote "leanci" "medium" 5).toOption == some (expectQuote 4 5) &&
    (rate != 835 || ((quote "leanci" "small" 60).toOption == some 2 && (quote "leanci" "2xlarge" 720).toOption == some 321)) &&
    !(quote "leanci" "3xlarge" 720).isOk && !(quote "leanci" "small" 721).isOk &&
    !(quote "leanci" "huge" 60).isOk) "quotes round the configured rate up to whole cents; the 720-minute cap"
  let leanciCatalog := JVal.obj (catalogFields "leanci")
  let catalogSizes := (leanciCatalog.fieldArr? "sizes").getD #[]
  check (catalogSizes.size == 8 &&
    (rate != 835 || (catalogSizes[0]!.field? "usd_per_hour").map renderCompact == some "0.01670"))
    "the catalog prices lean.ci small at 0.01670 USD per hour by default"
  let arm64CatalogSizes := catalogSizes.filter (fun s => ((s.fieldStr? "size").getD "").startsWith "arm64-")
  check (arm64CatalogSizes.size == 2 &&
    arm64CatalogSizes.all (fun s => (s.field? "usd_per_hour").map renderCompact == some "0.00000"))
    "the catalog shows both ARM64 sizes as free"
  -- The extend call is ready for the day `supportsExtend` is switched on.
  let extendRequest := leanciExtendRequest "aaaaaaaa-0000-4000-8000-000000000001" 600
  check (extendRequest.method == "POST" && extendRequest.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/extend" &&
    (extendRequest.body.map renderCompact) == some "{\"ttl_secs\":600}" &&
    leanciCatalog.fieldBool? "supports_extend" == some false)
    "extend request shape; without discovery the catalog keeps extend off"
  -- Discovery, both shapes: today's capabilities (no `lifecycle` block) and lean.ci#35/#38's.
  let today := capabilities 3 96 32 107520 4
  let lifecycle (extend : Bool) (parkResume : Bool := false) : JVal := today.setField "lifecycle" (.obj #[
    ("extend", .bool extend), ("snapshots", .bool true), ("restore_from_snapshot", .bool true),
    ("stop_keeps_disk", .bool parkResume), ("resume", .bool parkResume), ("parked_retention_secs", .nat 86400),
    ("fork", .bool false), ("usage", .bool false)])
  let catalogExtend (body : Option JVal) := (JVal.obj (catalogFields "leanci" body)).fieldBool? "supports_extend"
  let catalogStopResume (body : Option JVal) := (JVal.obj (catalogFields "leanci" body)).fieldBool? "supports_free_stop"
  check (!leanciSupportsExtend today && !leanciSupportsExtend (.obj #[]) && !leanciSupportsExtend (lifecycle false) &&
    leanciSupportsExtend (lifecycle true)) "extend is supported only when lifecycle.extend is true"
  check (!leanciSupportsStopResume today && !leanciSupportsStopResume (.obj #[]) &&
    !leanciSupportsStopResume (lifecycle true false) &&
    !leanciSupportsStopResume (today.setField "lifecycle" (.obj #[("stop_keeps_disk", .bool true), ("resume", .bool false)])) &&
    !leanciSupportsStopResume (today.setField "lifecycle" (.obj #[("stop_keeps_disk", .bool false), ("resume", .bool true)])) &&
    leanciSupportsStopResume (lifecycle true true))
    "stop/resume is supported only when both lifecycle.stop_keeps_disk and lifecycle.resume are true"
  check (catalogExtend none == some false && catalogExtend (some today) == some false &&
    catalogExtend (some (lifecycle false)) == some false && catalogExtend (some (lifecycle true)) == some true &&
    catalogStopResume none == some false && catalogStopResume (some today) == some false &&
    catalogStopResume (some (lifecycle true false)) == some false &&
    catalogStopResume (some (lifecycle true true)) == some true &&
    ((JVal.obj (catalogFields "leanci" (some (lifecycle true true)))).fieldArr? "sizes").map (·.size) == some 6)
    "the observed catalog follows lifecycle.extend and lifecycle.stop_keeps_disk/resume"
  let extendCalls ← IO.mkRef (#[] : Array Request)
  let discovered (body : JVal) (fails : Bool := false) : IO Provider := do
    return leanci (fun req => do
      if req.method == "GET" then return (if fails then .ok (503, .null) else .ok (200, body))
      extendCalls.modify (·.push req)
      return .ok (200, .obj #[("extended", .bool false)])) (← IO.mkRef #[]) (pure 0)
  check (!(← (← discovered today).supportsExtend) && !(← (← discovered (lifecycle false)).supportsExtend) &&
    !(← (← discovered (lifecycle true) true).supportsExtend) && (← (← discovered (lifecycle true)).supportsExtend))
    "the provider answers extend support from discovery, and no when it cannot read it"
  check (!(← (← discovered today).supportsStopResume) && !(← (← discovered (lifecycle true false)).supportsStopResume) &&
    !(← (← discovered (lifecycle true true) true).supportsStopResume) &&
    (← (← discovered (lifecycle true true)).supportsStopResume) && provider.resumeInPlace)
    "the provider answers stop/resume support from discovery and marks resumeInPlace"
  check ((← (← discovered (lifecycle true)).extend "aaaaaaaa-0000-4000-8000-000000000001" 900).isOk &&
    (← extendCalls.get).size == 1 && (← extendCalls.get).back!.idempotencyKey.isEmpty &&
    (← extendCalls.get).back!.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/extend" &&
    ((← extendCalls.get).back!.body.map renderCompact) == some "{\"ttl_secs\":900}")
    "extend posts the remaining seconds without an idempotency key; an already-covered 200 is success"
  let stopRequest := leanciStopRequest "aaaaaaaa-0000-4000-8000-000000000001"
  let resumeRequest := leanciResumeRequest "aaaaaaaa-0000-4000-8000-000000000001"
    { name := "orb-managed-dev-t", size := "small", ttlSeconds := 300, idempotencyKey := "rk1" }
  check (stopRequest.method == "POST" && stopRequest.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/stop" &&
    stopRequest.timeoutMs == 330000 &&
    (stopRequest.body.map renderCompact) == some "{\"keep_disk\":true}" &&
    resumeRequest.method == "POST" && resumeRequest.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/resume" &&
    resumeRequest.timeoutMs == 120000 &&
    resumeRequest.idempotencyKey == "rk1" &&
    (resumeRequest.body.map renderCompact) == some "{\"ttl_secs\":300}")
    "stop and resume request shapes match lean.ci#38"
  let lifecycleCalls ← IO.mkRef (#[] : Array Request)
  let resumeReply ← IO.mkRef (.obj #[("vm", .obj #[("id", .str "aaaaaaaa-0000-4000-8000-000000000001"),
    ("name", .str "orb-managed-a"), ("status", .str "queued")])])
  let parkProvider := leanci (fun req => do
    lifecycleCalls.modify (·.push req)
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/stop" then
      return .ok (200, .obj #[("vm", .obj #[("id", .str "aaaaaaaa-0000-4000-8000-000000000001"), ("status", .str "parked")])])
    if req.method == "POST" && req.path == "/vms/aaaaaaaa-0000-4000-8000-000000000001/resume" then
      return .ok (202, ← resumeReply.get)
    return .ok (404, .null)) (← IO.mkRef #[]) (pure 0)
  check ((← parkProvider.stop "aaaaaaaa-0000-4000-8000-000000000001").isOk &&
    ((← lifecycleCalls.get).back!.body.map renderCompact) == some "{\"keep_disk\":true}")
    "stop sends keep_disk: true"
  let .ok resumedVm ← parkProvider.resume "aaaaaaaa-0000-4000-8000-000000000001"
      { name := "orb-managed-a", size := "small", ttlSeconds := 300, idempotencyKey := "rk1" }
    | throw (IO.userError "leanci resume failed")
  check (resumedVm.providerId == "aaaaaaaa-0000-4000-8000-000000000001" && resumedVm.state == "queued" &&
    (← lifecycleCalls.get).back!.idempotencyKey == "rk1" &&
    ((← lifecycleCalls.get).back!.body.map renderCompact) == some "{\"ttl_secs\":300}")
    "resume returns the same provider ID in place and forwards idempotency key and ttl_secs"
  resumeReply.set (.obj #[("vm", .obj #[("id", .str "aaaaaaaa-0000-4000-8000-000000000001"),
    ("status", .str "parked"), ("error", .str "resume failed: engine out of disk")])])
  let failedResume ← parkProvider.resume "aaaaaaaa-0000-4000-8000-000000000001"
    { name := "orb-managed-a", size := "small", ttlSeconds := 300, idempotencyKey := "rk2" }
  check (match failedResume with | .error e => e.code == "provider_resume_failed" | .ok _ => false)
    "parked reply with resume failed error is reported as provider_resume_failed"

  let spec : SpawnSpec := { name := "orb-managed-dev-t", size := "small", ttlSeconds := 300, idempotencyKey := "k1" }
  let .ok created ← provider.spawn spec | throw (IO.userError "spawn failed")
  let sent := (← requests.get).back!
  let body := sent.body.getD .null
  check (created.providerId.length == 36 && !provider.isReady created.state && sent.idempotencyKey == "k1" &&
    body.fieldStr? "runner_label" == some "lean-2vcpu-ubuntu-2604" && body.fieldUInt64? "ttl_secs" == some 300 &&
    (body.field? "memory_mib").isNone && (body.field? "snapshot_id").isNone) "create wire contract; queued is not ready"
  let .ok wide := leanciSpawnBody { spec with size := "2xlarge" } | throw (IO.userError "2xlarge body")
  check (wide.fieldStr? "runner_label" == some "lean-32vcpu-ubuntu-2604" && wide.fieldUInt64? "memory_mib" == some 98304 &&
    (leanciProfile? "lean-32vcpu-ubuntu-2604").map (·.size.name) == some "2xlarge" &&
    !(leanciSpawnBody { spec with size := "3xlarge" }).isOk) "32-vCPU profile is 96 GiB; impossible size rejected"
  let live := capabilities 3 96 32 107520 4
  let ovhCatalogSizes := entry.sizes.filter (fun s => !s.name.startsWith "arm64-")
  check ((leanciCatalogProfiles live).size == 6 && ovhCatalogSizes.all (fun size => size.ramGb * 1024 ≤ 107520) &&
    ((.obj (catalogFields "leanci" (some live)) : JVal).fieldArr? "sizes").map (·.size) == some 6 &&
    (leanciCatalogProfiles (capabilities 3 96 32 65536 4)).size == 4 &&
    (leanciCatalogProfiles (capabilities 3 8 32 107520 4)).size == 3 &&
    (leanciCatalogProfiles (capabilities 3 96 32 107520 0)).isEmpty &&
    (leanciCatalogProfiles (capabilities 0 96 32 107520 4)).isEmpty &&
    (leanciCatalogProfiles (.obj #[])).isEmpty) "catalog uses live bootable capacity, not aggregate pool memory"
  let managed := live.setField "managed_sizes" (.arr #[.obj #[
    ("size", .str "xlarge"), ("runner_label", .str "lean-16vcpu-ubuntu-2604"),
    ("vcpus", .nat 16), ("memory_mib", .nat 32768), ("max_launchable_now", .nat 1)]])
  let .ok xlarge := leanciSpawnBody { spec with size := "xlarge" } | throw (IO.userError "xlarge body")
  let .ok large := leanciSpawnBody { spec with size := "large" } | throw (IO.userError "large body")
  check ((leanciCatalogProfiles managed).map (·.1.size.name) == #["xlarge"] &&
    xlarge.fieldUInt64? "memory_mib" == some 65536 && large.fieldUInt64? "memory_mib" == some 32768)
    "managed catalog takes precedence and launches with the advertised RAM"
  -- lean.ci's OVH runner profiles: 8 vCPU is 32 GiB, 16 vCPU 64 GiB (lfglabs-dev/lean.ci runner_profiles).
  check ((leanciProfiles.filter (·.arch == "x86_64")).map (fun p => (p.size.cpu, p.size.ramGb)) ==
      #[(2, 8), (4, 16), (8, 32), (16, 64), (24, 96), (32, 96)] &&
    (leanciProfiles.filter (·.arch == "x86_64")).all (fun p => (p.memoryMiB.getD (p.size.ramGb.toUInt64 * 1024)) == p.size.ramGb.toUInt64 * 1024 &&
      p.size.ramGb.toUInt64 * 1024 ≤ leanciMaxBootableMemoryMiB))
    "every OVH size has its label's RAM, within the bootable ceiling"
  -- ARM64 profiles reject Boat fallback, unready capabilities (even when OVH pool fits with waitable reason),
  -- saturated ARM64 max_launchable_now=0, >43200s TTL, memory overrides, snapshots, and lifecycle flags.
  let unreadyArm64Waitable := (live.setField "pool" (.obj #[("online_engines", .nat 3), ("total_vcpus", .nat 96)])).setField
    "arm64_profiles" (.arr #[
      .obj #[("size", .str "arm64-large"), ("ready", .bool false), ("unavailable_reason", .str "pool_vcpus")]])
  check (!leanciBoatMatchable "arm64-large" && !leanciBoatMatchable "arm64-2xlarge" &&
    managedMachineArch "leanci" "arm64-large" == "aarch64" &&
    managedMachineArch "leanci" "large" == "x86_64" &&
    !leanciProfileSupportsExtend "arm64-large" &&
    !leanciProfileSupportsStopResume "arm64-large" &&
    !leanciProfileSupportsSnapshots "arm64-2xlarge" &&
    (leanciFitsPool? "lean-8vcpu-ubuntu-2404-arm64" 8 32768 unreadyArm64Waitable == some true) &&
    (leanciAvailabilityNow { spec with size := "arm64-large" }
      (.obj #[("arm64_profiles", .arr #[.obj #[("size", .str "arm64-large"), ("ready", .bool false)]])])).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "arm64-large" } unreadyArm64Waitable).status == .saturated &&
    (leanciAvailabilityNow { spec with size := "arm64-large" }
      (.obj #[("arm64_profiles", .arr #[.obj #[("size", .str "arm64-large"), ("ready", .bool true), ("max_launchable_now", .nat 0), ("blocking_reason", .str "quota_vcpus")]])])).status == .saturated &&
    (leanciAvailabilityNow { spec with size := "arm64-large" }
      (.obj #[("arm64_profiles", .arr #[.obj #[("size", .str "arm64-large"), ("ready", .bool true), ("max_launchable_now", .nat 2)]])])).status == .available &&
    !(leanciSpawnBody { spec with size := "arm64-large", ttlSeconds := 43201 }).isOk &&
    !(leanciSpawnBody { spec with size := "arm64-large", memoryMiB := some 65536 }).isOk &&
    !(leanciSpawnBody { spec with size := "arm64-large", fromSnapshot := "11111111-1111-1111-1111-111111111111" }).isOk &&
    (leanciSpawnBody { spec with size := "arm64-2xlarge", ttlSeconds := 3600 }).isOk)
    "ARM64 profiles enforce readiness, saturation, TTL, fixed memory, snapshot, lifecycle, and Boat fallback invariants"
  -- A lean.ci whose managed_sizes still lists large at 16 GiB: the 8-vCPU profile,
  -- launchable at 32 GiB, answers for large; a full profile is still saturated.
  let staleManaged (launchable : Nat) : JVal :=
    (live.setField "managed_sizes" (.arr #[.obj #[
      ("size", .str "large"), ("runner_label", .str "lean-8vcpu-ubuntu-2604"),
      ("vcpus", .nat 8), ("memory_mib", .nat 16384), ("max_launchable_now", .nat 2)]])).setField "profiles"
      (.arr #[.obj #[("runner_label", .str "lean-8vcpu-ubuntu-2604"),
        ("default_memory_mib", .nat 32768), ("max_launchable_now", .nat launchable),
        ("blocking_reason", if launchable == 0 then .str "pool_vcpus" else .null)]])
  check ((leanciAvailabilityOf { spec with size := "large" } (staleManaged 1)).status == .available &&
    (leanciAvailabilityOf { spec with size := "large" } (staleManaged 0)).status == .saturated)
    "large at 32 GiB uses the 8-vCPU profile when managed_sizes still says 16 GiB"
  -- CI holds 24 of each engine's 32 vCPUs: only sizes up to 8 vCPU fit now, but
  -- every size the pool can boot stays listed, marked waits_for_capacity.
  let busyProfile (profile : LeanciProfile) : JVal :=
    let fits := profile.size.cpu ≤ 8
    .obj #[("runner_label", .str profile.runnerLabel), ("default_memory_mib", .nat (profile.size.ramGb * 1024)),
      ("max_launchable_now", .nat (if fits then 3 else 0)), ("blocking_reason", if fits then .null else .str "pool_vcpus")]
  let busy : JVal := .obj #[
    ("pool", .obj #[("online_engines", .nat 3), ("total_vcpus", .nat 96),
      ("largest_single_vm", .obj #[("vcpus", .nat 8), ("memory_mib", .nat 54272)])]),
    ("effective", .obj #[("schedulable_vcpus", .nat 24), ("schedulable_memory_mib", .nat 196608),
      ("largest_bootable_vm", .obj #[("vcpus", .nat 8), ("memory_mib", .nat 54272)])]),
    ("limits", .obj #[("memory_mib", .obj #[("min", .nat 4096), ("max", .nat 107520), ("step", .nat 1024)])]),
    ("profiles", .arr (leanciProfiles.map busyProfile))]
  let busyCatalog := leanciCatalogProfiles busy
  let busySizes := ((JVal.obj (catalogFields "leanci" (some busy))).fieldArr? "sizes").getD #[]
  check (busyCatalog.map (fun (p, c) => (p.size.name, c.wire)) == #[
      ("small", "available_now"), ("default", "available_now"), ("large", "available_now"),
      ("xlarge", "waits_for_capacity"), ("lean-24vcpu", "waits_for_capacity"), ("2xlarge", "waits_for_capacity")] &&
    busySizes.map (fun (item : JVal) => (item.fieldStr? "size", item.fieldStr? "capacity")) == #[
      (some "small", some "available_now"), (some "default", some "available_now"),
      (some "large", some "available_now"), (some "xlarge", some "waits_for_capacity"),
      (some "lean-24vcpu", some "waits_for_capacity"), (some "2xlarge", some "waits_for_capacity")] &&
    (leanciAvailabilityNow { spec with size := "xlarge" } busy).status == .saturated &&
    (leanciAvailabilityNow { spec with size := "xlarge" } busy).reason == "pool_vcpus" &&
    (leanciAvailabilityOf { spec with size := "xlarge" } busy).status == .degraded &&
    (leanciAvailabilityOf { spec with size := "xlarge" } busy).reason == "waits_for_capacity" &&
    (leanciAvailabilityOf { spec with size := "small" } busy).status == .available)
    "every bootable size stays listed with its live state; a waiting size is admitted to wait in lean.ci's queue"
  -- The workspace quota is not waitable (lean.ci refuses that create with 429), nor is
  -- a size the pool can never boot.
  let quotaFull := busy.setField "quota" (.obj #[("available_vcpus", .nat 8)])
  check ((leanciAvailabilityOf { spec with size := "xlarge" } quotaFull).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "xlarge", memoryMiB := some 108544 } busy).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "xlarge" }
      (busy.setField "pool" (.obj #[("online_engines", .nat 0), ("total_vcpus", .nat 0)]))).status == .saturated)
    "quota, an impossible size and an empty pool are still refused before any create"
  -- Wait policy: Boat matches up to 16 vCPU / 32 GB; the bounds of a wait.
  check (leanciBoatMatchable "small" && leanciBoatMatchable "default" && leanciBoatMatchable "large" &&
    !leanciBoatMatchable "xlarge" && !leanciBoatMatchable "lean-24vcpu" && !leanciBoatMatchable "2xlarge" &&
    !leanciBoatMatchable "large" (some 33792) && !leanciBoatMatchable "nope" &&
    leanciMaxWaitMinutesOf none == 30 && leanciMaxWaitMinutesOf (some "45") == 45 &&
    leanciMaxWaitMinutesOf (some "0") == 30 && leanciMaxWaitMinutesOf (some "721") == 30 &&
    leanciFallbackAfterSecsOf none == 180 && leanciFallbackAfterSecsOf (some "60") == 60 &&
    leanciFallbackAfterSecsOf (some "x") == 180)
    "sizes Boat can match, and the configured wait bounds"
  check (OrbCore.Managed.leanciClosestBoatSize "small" == some "default" &&
    OrbCore.Managed.leanciClosestBoatSize "default" == some "large" &&
    OrbCore.Managed.leanciClosestBoatSize "large" == some "xlarge" &&
    OrbCore.Managed.leanciClosestBoatSize "xlarge" == none &&
    OrbCore.Managed.leanciQueuesOnly (some "xlarge") && OrbCore.Managed.leanciQueuesOnly (some "2xlarge") &&
    !OrbCore.Managed.leanciQueuesOnly (some "large") && !OrbCore.Managed.leanciQueuesOnly none)
    "a fallback rents the smallest Boat size with the same vCPUs and RAM; big sizes only queue"
  -- Queue position and ETA, when lean.ci reports them.
  -- lean.ci #91: `vm.queue` {position, ahead, eta_secs, eta_at, eta_basis} while queued.
  check (leanciQueueInfo (.obj #[("status", .str "queued"), ("queue", .obj #[("position", .nat 2), ("ahead", .nat 1),
      ("eta_secs", .nat 240), ("eta_at", .str "2026-12-10T21:00:00Z"), ("eta_basis", .str "running VM expiries")])]) ==
      (some 2, some 240) &&
    leanciQueueInfo (.obj #[("queue", .obj #[("position", .nat 1), ("ahead", .nat 0), ("eta_secs", .null),
      ("eta_at", .null)])]) == (some 1, none) &&
    leanciQueueInfo (.obj #[("status", .str "queued"), ("queue_position", .nat 2), ("eta_secs", .nat 240)]) == (none, none) &&
    leanciQueueInfo (.obj #[("status", .str "queued")]) == (none, none) &&
    provider.isQueued "queued" && !provider.isQueued "provisioning" && !provider.isReady "queued" &&
    !provider.isStopped "queued")
    "queued is neither ready nor stopped; position and ETA are read when present"
  -- Sizes beyond one engine or the per-VM RAM ceiling, or an empty pool, are not listed.
  let halfPool := busy.setField "pool" (.obj #[("online_engines", .nat 2), ("total_vcpus", .nat 32)])
  let lowCeiling := busy.setField "limits" (.obj #[("memory_mib", .obj #[("max", .nat 65536)])])
  let emptyPool := busy.setField "pool" (.obj #[("online_engines", .nat 0), ("total_vcpus", .nat 0)])
  check ((leanciCatalogProfiles halfPool).map (·.1.size.name) == #["small", "default", "large", "xlarge"] &&
    (leanciCatalogProfiles lowCeiling).map (·.1.size.name) == #["small", "default", "large", "xlarge"] &&
    (leanciCatalogProfiles emptyPool).isEmpty &&
    (((JVal.obj (catalogFields "leanci")).fieldArr? "sizes").getD #[]).all (fun (item : JVal) => (item.field? "capacity").isNone))
    "a size beyond one engine or the RAM ceiling is hidden; without an observation sizes carry no live state"
  let heterogeneous (ceiling : Option Nat) (slot : JVal) : JVal := .obj (
    (ceiling.map (fun value => #[("largest_bootable_memory_mib", JVal.nat value)])).getD #[] ++ #[
    ("pool", .obj #[("online_engines", .nat 2)]),
    ("effective", .obj #[("schedulable_vcpus", .nat 48), ("schedulable_memory_mib", .nat 98304),
      ("largest_bootable_vm", slot)]),
    ("profiles", .arr #[.obj #[("runner_label", .str "lean-16vcpu-ubuntu-2604"),
      ("default_memory_mib", .nat 65536), ("max_launchable_now", .nat 1)]])])
  let mixed := heterogeneous (some 65536) (.obj #[("vcpus", .nat 32), ("memory_mib", .nat 32768)])
  check ((leanciCatalogProfiles mixed).map (·.1.size.name) == #["xlarge"] &&
    (leanciAvailabilityOf { spec with size := "xlarge" } mixed).status == .available)
    "heterogeneous pool uses profile launchability, not the CPU-first selected engine"
  let withoutSlotMemory := heterogeneous (some 107520) (.obj #[("vcpus", .nat 32)])
  check ((leanciAvailabilityOf { spec with size := "xlarge" } withoutSlotMemory).status == .available &&
    (leanciAvailabilityOf { spec with size := "xlarge" }
      (heterogeneous (some 16384) .null)).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "xlarge" }
      (heterogeneous none .null)).status == .available &&
    (leanciAvailabilityOf { spec with size := "xlarge", memoryMiB := some 108544 }
      (heterogeneous none .null)).status == .saturated)
    "top-level memory ceiling works without slot memory; absent ceiling uses global bound"
  check ((leanciAvailabilityOf { spec with size := "xlarge", memoryMiB := some 98304 } mixed).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "xlarge", memoryMiB := some 98304 }
      withoutSlotMemory).status == .unknown)
    "custom memory cannot infer a fitting engine from default-profile launchability"
  let incomplete := .obj #[("pool", .obj #[("online_engines", .nat 3)]),
    ("effective", .obj #[("schedulable_vcpus", .nat 96), ("schedulable_memory_mib", .nat 323796),
      ("largest_bootable_vm", .obj #[("vcpus", .nat 32), ("memory_mib", .nat 107520)])]),
    ("profiles", .arr #[.obj #[("runner_label", .str "lean-2vcpu-ubuntu-2604")]])]
  check ((leanciAvailabilityOf spec incomplete).status == .unknown &&
    (leanciCatalogProfiles incomplete).isEmpty) "missing launchability is not available"
  check ((leanciAvailabilityOf { spec with size := "2xlarge" } live).status == .available &&
    (leanciAvailabilityOf { spec with memoryMiB := some 108544 } live).status == .saturated &&
    (leanciAvailabilityOf { spec with size := "3xlarge" } live).status == .unknown)
    "live service retains 32 vCPU/96 GiB and rejects oversized or unknown requests"
  check (!(leanciSpawnBody { spec with memoryMiB := some 5000 }).isOk &&
    !(leanciSpawnBody { spec with memoryMiB := some 108544 }).isOk &&
    !(leanciSpawnBody { spec with memoryMiB := some 131072 }).isOk &&
    (leanciSpawnBody { spec with memoryMiB := some 107520 }).isOk &&
    (leanciSpawnBody { spec with memoryMiB := some 4096 }).isOk &&
    !(leanciSpawnBody { spec with ttlSeconds := 30 }).isOk &&
    ((leanciSpawnBody { spec with fromSnapshot := "orb-node-base" }).toOption.bind (·.field? "snapshot_id")).isNone &&
    !(leanciSpawnBody { spec with fromSnapshot := "warm-label" }).isOk)
    "memory bounds, TTL floor, base image is a fresh VM, a snapshot label never boots fresh"
  let .ok _ ← provider.spawn { spec with fromSnapshot := "warm", idempotencyKey := "k2" }
    | throw (IO.userError "spawn from a snapshot label failed")
  check (((← requests.get).back!.body.getD .null).fieldStr? "snapshot_id" == some "bbbbbbbb-0000-4000-8000-000000000001")
    "a snapshot label resolves to the ready snapshot's ID, not the failed one"
  let beforeMissing := (← requests.get).size
  check (!(← provider.spawn { spec with fromSnapshot := "no-such", idempotencyKey := "k3" }).isOk &&
    (← requests.get).size == beforeMissing + 1) "an unknown snapshot label rents nothing"
  let before := (← requests.get).size
  check (!(← provider.spawn { spec with idempotencyKey := "" }).isOk && (← requests.get).size == before)
    "idempotency key required before I/O"

  let .ok machines ← provider.list | throw (IO.userError "list failed")
  check (machines.size == 1 && machines.all (fun m => provider.isReady m.state) && provider.isStopped "reaped" &&
    provider.isStopped "parked" && !provider.isStopped "snapshotting") "list and state mapping"
  check ((← provider.destroy "aaaaaaaa-0000-4000-8000-000000000001").isOk && (← provider.destroy "bbbbbbbb-0000-4000-8000-000000000001").isOk) "destroy; 404 is idempotent"
  check ((← provider.stop "aaaaaaaa-0000-4000-8000-000000000001").isOk && !(← provider.extend "aaaaaaaa-0000-4000-8000-000000000001" 600).isOk &&
    !(← provider.resume "aaaaaaaa-0000-4000-8000-000000000001" spec).isOk) "stop treats 404 as already gone, and an extend/resume the mock server does not serve fails, not faked"

  check (← provider.writeFile "aaaaaaaa-0000-4000-8000-000000000001" "/home/user/.orb/enroll.env" "A=1\n").isOk "file upload"
  let file := (← requests.get).back!
  check (file.method == "PUT" && (file.body.getD .null).fieldStr? "content_b64" == some "QT0xCg==" &&
    (file.body.getD .null).fieldNat? "mode" == some 384) "PUT, base64, mode 0600"
  let .ok ran ← provider.exec "aaaaaaaa-0000-4000-8000-000000000001" "true" 90 | throw (IO.userError "exec failed")
  let exec := ((← requests.get).back!.body.getD .null)
  check (ran.fieldInt? "exit_code" == some 0 && exec.fieldBool? "as_root" == some true &&
    ((exec.fieldArr? "command").map (·.size)) == some 3 && exec.fieldNat? "timeout_secs" == some 90) "exec argv as root"
  check (!(← provider.exec "aaaaaaaa-0000-4000-8000-000000000002" "true" 10).isOk && !(← provider.exec "aaaaaaaa-0000-4000-8000-000000000003" "true" 10).isOk)
    "exec without an exit code, or on a stopped VM, is a failure"
  let beforeLong := (← requests.get).size
  check (!(← provider.exec "aaaaaaaa-0000-4000-8000-000000000001" (String.ofList (List.replicate 5000 'x')) 10).isOk &&
    (← requests.get).size == beforeLong) "oversized exec argument refused before I/O"
  check ((← requests.get).back!.timeoutMs == 130000) "client waits longer than the server's guest wait"

  check ((← provider.saveSnapshot "aaaaaaaa-0000-4000-8000-000000000001" "warm").isOk) "snapshot save"
  let .ok snap ← provider.getSnapshot "warm" | throw (IO.userError "snapshot lookup failed")
  let beforeDelete := (← requests.get).size
  check (snap.status == "ready" && snap.sizeBytes == some 4096 && !(← provider.getSnapshot "absent").isOk &&
    (← provider.deleteSnapshot "warm").isOk && (← requests.get).size == beforeDelete + 4 &&
    (← provider.deleteSnapshot "absent").isOk && !(← provider.saveSnapshot "x" "bad label").isOk)
    "ready snapshot preferred over a failed one; delete removes every entry with the label"

  -- Capacity preflight: saturation cases, repo/snapshot queries and the 20 s cache.
  requests.set #[]
  let observe (s : SpawnSpec) : IO Availability := do
    let .ok value ← provider.availability s | throw (IO.userError "availability failed")
    return value
  check ((← observe spec).status == .available) "capacity available"
  check ((← observe spec).status == .available && (← requests.get).size == 1) "cached within 20 s"
  let observedFields ← catalogFieldsObserved "leanci" transport cache clock.get
  check (((.obj observedFields : JVal).fieldArr? "sizes").map (·.size) == some 6 &&
    (← requests.get).size == 1) "catalog shares the capability cache"
  let failedCatalog ← catalogFieldsObserved "leanci" (fun _ => pure (.error { code := "provider_http_error" }))
    (← IO.mkRef #[]) clock.get
  let failedObj : JVal := .obj failedCatalog
  check ((failedObj.fieldArr? "sizes").map (·.size) == some leanciProfiles.size &&
    failedObj.fieldBool? "supports_extend" == some false &&
    failedObj.fieldBool? "supports_free_stop" == some false &&
    ((failedObj.fieldArr? "sizes").getD #[]).all (fun (item : JVal) => (item.field? "capacity").isNone))
    "catalog lookup failure retains only conservative declarations"
  clock.set 20001
  caps.set (capabilities 0 64 32 131072 4)
  check ((← observe spec).status == .saturated && (← requests.get).size == 2) "no engines; cache expired"
  clock.set 50000
  caps.set (capabilities 3 0 32 131072 4)
  check ((← observe spec).status == .saturated) "no schedulable vCPUs"
  clock.set 80000
  caps.set (capabilities 3 64 1 131072 4)
  check ((← observe spec).status == .available) "CPU-first slot does not override launchable default profile"
  clock.set 110000
  caps.set (capabilities 3 64 32 131072 0 (.str "quota_vcpus"))
  let quota ← observe spec
  check (quota.status == .saturated && quota.reason == "quota_vcpus") "profile not launchable"
  clock.set 140000
  caps.set (.obj #[])
  check ((← observe spec).status == .unknown) "uninterpretable capabilities are unknown, not available"
  discard <| observe { spec with repo := "Layr-Labs/evm.fast" }
  check ((← requests.get).back!.path == "/vms/capabilities?repo=Layr-Labs%2Fevm.fast") "repo query"
  discard <| observe { spec with fromSnapshot := "11111111-2222-3333-4444-555555555555" }
  check ((← requests.get).back!.path == "/vms/capabilities?snapshot_id=11111111-2222-3333-4444-555555555555") "snapshot query"


  -- A create refused for room (lean.ci 503, its 429 vCPU quota, or an explicit
  -- `provider_at_capacity`) is the capacity refusal the provider choice falls back on.
  let createReply ← IO.mkRef ((503 : Nat), JVal.null)
  let refusing := leanci (fun req => do
    if req.method == "POST" && req.path == "/vms" then return .ok (← createReply.get)
    return .ok (404, .null)) (← IO.mkRef #[]) (pure 0)
  let refusalOf (reply : Nat × JVal) : IO String := do
    createReply.set reply
    match ← refusing.spawn { spec with idempotencyKey := "cap" } with
    | .error e => return s!"{e.status}:{e.code}"
    | .ok _ => return "created"
  check ((← refusalOf (503, .null)) == "503:provider_at_capacity" &&
    (← refusalOf (503, .obj #[("ok", .bool false), ("code", .str "unavailable")])) == "503:provider_at_capacity" &&
    (← refusalOf (429, .obj #[("code", .str "concurrency_cap_exceeded")])) == "503:provider_at_capacity" &&
    (← refusalOf (409, .obj #[("code", .str "provider_at_capacity")])) == "503:provider_at_capacity")
    "503, 429 and provider_at_capacity on POST /vms are a capacity refusal"
  check ((← refusalOf (500, .null)) == "500:provider_http_error" &&
    (← refusalOf (400, .obj #[("code", .str "bad_request")])) == "400:provider_http_error" &&
    (← refusalOf (422, .null)) == "422:provider_http_error")
    "other failures keep their status: a 5xx stays uncertain, a 4xx stays a definitive error"
  let gateway : ProviderError := { status := 502, code := "provider_http_error" }
  let lost : ProviderError := { status := 0, code := "provider_transport_failed_outcome_uncertain" }
  check (leanciCreateRefusal gateway == gateway && leanciCreateRefusal lost == lost)
    "a gateway error or a lost connection is never taken as a refusal: the VM may exist"

  -- The fallback after a refused create (`chooseManagedProviderAfterRefusal`).
  let defaultChoice : OrbCore.Managed.ManagedProviderChoice := { provider := "leanci" }
  let boatTakes : String → Id (Option String) := fun _ => pure none
  let boatFull : String → Id (Option String) := fun p => pure (if p == "boat" then some "provider_at_capacity" else none)
  let after (named? : Option String) (pinned : Bool) (choice : OrbCore.Managed.ManagedProviderChoice)
      (error : String) (refusal : String → Id (Option String)) :=
    Id.run (OrbCore.Managed.chooseManagedProviderAfterRefusal named? pinned choice error refusal)
  check (after none false defaultChoice "provider_at_capacity" boatTakes ==
      some { provider := "boat", fallbackFrom := "leanci", fallbackReason := "provider_at_capacity" })
    "an unnamed spawn refused for capacity by the default moves to Boat, with the reason"
  check ((after (some "leanci") false defaultChoice "provider_at_capacity" boatTakes).isNone &&
    (after none true defaultChoice "provider_at_capacity" boatTakes).isNone &&
    (after none false defaultChoice "provider_http_error" boatTakes).isNone &&
    (after none false defaultChoice "provider_transport_failed_outcome_uncertain:vm-1" boatTakes).isNone &&
    (after none false defaultChoice "provider_at_capacity" boatFull).isNone &&
    (after none false { provider := "boat" } "provider_at_capacity" boatTakes).isNone &&
    (after none false { provider := "boat", fallbackFrom := "leanci", fallbackReason := "default_provider_at_capacity" }
      "provider_at_capacity" boatTakes).isNone)
    "named, pinned, other errors, a full fallback, or an already moved request keep the error"
  -- A queued spawn Boat can match that waited past the short threshold moves to Boat at
  -- the closest Boat size; a size Boat cannot match never moves, whatever the error.
  let afterSized (size? : Option String) (error : String) :=
    Id.run (OrbCore.Managed.chooseManagedProviderAfterRefusal none false defaultChoice error boatTakes size?)
  check (afterSized (some "large") "provider_wait_exceeded" ==
      some { provider := "boat", fallbackFrom := "leanci", fallbackReason := "provider_wait_exceeded", size? := some "xlarge" } &&
    afterSized none "provider_wait_exceeded" ==
      some { provider := "boat", fallbackFrom := "leanci", fallbackReason := "provider_wait_exceeded" } &&
    (afterSized (some "xlarge") "provider_wait_exceeded").isNone &&
    (afterSized (some "2xlarge") "provider_at_capacity").isNone &&
    (afterSized (some "large") "provider_capacity_timeout").isNone)
    "a wait past the threshold falls back at the closest size; big sizes and a timed-out wait never move"
  let chooseFrom (size? : Option String) : OrbCore.Managed.ManagedProviderChoice :=
    Id.run (OrbCore.Managed.chooseManagedProvider none "leanci" false
      (fun p => pure (if p == "leanci" then some "provider_at_capacity" else none))
      (!OrbCore.Managed.leanciQueuesOnly size?))
  check ((chooseFrom (some "xlarge")).provider == "leanci" && (chooseFrom (some "large")).provider == "boat")
    "a refused big lean.ci size stays at lean.ci instead of moving to Boat before the create"

  -- The row keeps the decision and its spawn-to-ready time.
  let stamped := ({ provider := "boat", fallbackFrom := "leanci", fallbackReason := "provider_at_capacity" } :
    OrbCore.Managed.ManagedProviderChoice).stamp { id := "vm-1", sandboxName := "orb-managed-x", provider := "boat" }
  check (stamped.fallbackFrom == "leanci" && stamped.fallbackReason == "provider_at_capacity" &&
    (OrbCore.Managed.providerFallbackJVal "boat" "leanci" "provider_at_capacity" |> renderCompact) ==
      "{\"from\":\"leanci\",\"to\":\"boat\",\"reason\":\"provider_at_capacity\"}" &&
    OrbCore.Managed.providerFallbackJVal "leanci" "" "" == .null) "fallback stamp and wire shape"
  let item (m : OrbCore.Managed.ManagedMachine) : JVal :=
    (OrbBin.Json.parse (OrbCore.Managed.renderManagedMachineItemJson m)).toOption.getD .null
  let readyItem := item { stamped with createdAtSec := 1000, readyAtSec := 1094 }
  let waitingItem := item { id := "vm-2", sandboxName := "orb-managed-y", provider := "leanci", createdAtSec := 1000 }
  check (readyItem.fieldUInt64? "spawn_to_ready_sec" == some 94 && readyItem.fieldUInt64? "ready_at_sec" == some 1094 &&
    ((readyItem.field? "provider_fallback").bind (·.fieldStr? "reason")) == some "provider_at_capacity" &&
    waitingItem.field? "spawn_to_ready_sec" == some .null && waitingItem.field? "ready_at_sec" == some .null &&
    waitingItem.field? "provider_fallback" == some .null &&
    OrbCore.Managed.managedSpawnToReadySec? { stamped with createdAtSec := 0, readyAtSec := 50 } == none)
    "machine items report the fallback and the spawn-to-ready time, null until known"

end OrbCore.ManagedProviderLeanciTests
