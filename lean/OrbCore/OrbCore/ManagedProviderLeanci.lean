/-
  lean.ci managed provider (`https://api.lean.ci/v1`), named `leanci` only.
  Wire contract read from `lfglabs-dev/lean.ci` `crates/leanci-ctrl/src/vms.rs`:
  `POST /vms` (202, `{vm}`), `GET /vms`, `GET|DELETE /vms/:id`, `POST /vms/:id/exec`
  (argv array, `as_root`), `PUT /vms/:id/files` (`content_b64`), `POST /vms/:id/snapshots`,
  `GET /vms/snapshots`, `DELETE /vms/snapshots/:id`, `GET /vms/capabilities`.
  Live TTL extension (`POST /vms/:id/extend`, lfglabs-dev/lean.ci#35) and park/resume
  (`POST /vms/:id/stop`, `POST /vms/:id/resume`, lfglabs-dev/lean.ci#38) are
  discovered from `GET /vms/capabilities` `lifecycle` (`leanciSupportsExtend`,
  `leanciSupportsStopResume`). A deployment without those flags behaves as before.
-/
import OrbCore.ProcessState
import OrbCore.ManagedProvider
import OrbBin.PosixExt

namespace OrbCore.ManagedProvider

open OrbBin.Json OrbBin.HttpClient

structure LeanciProfile where
  size : Size
  aliases : Array String := #[]
  runnerLabel : String
  /-- Target CPU architecture (`x86_64` for OVH engines, `aarch64` for Attack Compute). -/
  arch : String := "x86_64"
  /-- Sent as `memory_mib`, so the VM gets the catalogue's RAM whatever the label's default. -/
  memoryMiB : Option UInt64 := none
  /-- Per-profile lifecycle capabilities (ARM64 profiles default to create/exec/files/tunnel/delete only). -/
  supportsExtend : Bool := true
  supportsStopResume : Bool := true
  supportsSnapshots : Bool := true

/-- lean.ci's internal price of one vCPU-hour, in milli-cents, from
    `SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR` (cents, up to three decimals).
    The default, 0.835 cents, is the OVH engine cost: a Game-2 (Ryzen 9 9950X3D,
    32 vCPUs) in Gravelines lists at about EUR 180 / USD 195 a month before tax,
    so 19500 cents / 730 h / 32 vCPUs. Boat's list price is 0.9 cents per vCPU-hour,
    so a lean.ci machine's recorded cost compares with a Boat machine of the same
    size. `0` makes lean.ci free again (no quote, no daily spend). An unparsable
    value keeps the default. -/
def leanciMilliCentsPerVcpuHourOf (raw? : Option String) : UInt64 := Id.run do
  let default : UInt64 := 835
  let some raw := raw? | return default
  let text := raw.trimAscii.toString
  let (whole, frac) := match text.splitOn "." with
    | [w] => (w, "")
    | [w, f] => (w, f)
    | _ => ("", "x")
  if frac.length > 3 || (whole.isEmpty && frac.isEmpty) then return default
  let some w := (if whole.isEmpty then some 0 else whole.toNat?) | return default
  let some f := (if frac.isEmpty then some 0 else frac.toNat?) | return default
  return (w * 1000 + f * 10 ^ (3 - frac.length)).toUInt64

/-- The rate when `SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR` is unset: 0.835 cents. -/
def leanciDefaultMilliCentsPerVcpuHour : UInt64 := leanciMilliCentsPerVcpuHourOf none

/-- The configured rate, read from `SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR` on first use
    and kept for the life of the process (`leanciRateCache`). Every path that quotes, charges,
    caps or shows a lean.ci price passes it on; pure helpers default to
    `leanciDefaultMilliCentsPerVcpuHour`. Until 10 Dec 2026 an `initialize` read it at start-up,
    which made turbo-lean refuse to cache this module and every OrbCore module importing it. -/
def leanciMilliCentsPerVcpuHour : IO UInt64 := do
  if let some rate ← leanciRateCache.get then return rate
  let rate := leanciMilliCentsPerVcpuHourOf (← IO.getEnv "SANDBOXED_MANAGED_LEANCI_CENTS_PER_VCPU_HOUR")
  leanciRateCache.set (some rate)
  return rate

/-- Sizes decided by Thomas (plan, lean.ci item 3), priced at `rate` milli-cents
    per vCPU-hour (`leanciMilliCentsPerVcpuHour`). Disk is the root filesystem a
    guest reports. Only `small` has been measured (2026-11-13, dev): 98 GB, of
    which about 14 GB is free on a fresh VM, the rest being the image and
    toolchains; `/workspace` is on the same filesystem. The larger sizes still
    carry the planned disk figures. RAM is lean.ci's runner profile for the label
    (`runner_profiles`: 2 vCPU 8 GiB, 4 → 16, 8 → 32, 16 → 64, 24 → 96, 32 → 96),
    every one under `leanciMaxBootableMemoryMiB`. -/
def leanciProfilesAt (rate : UInt64) : Array LeanciProfile := #[
  { size := { name := "small", cpu := 2, ramGb := 8, diskGb := 98, milliCentsPerHour := 2 * rate },
    runnerLabel := "lean-2vcpu-ubuntu-2604" },
  { size := { name := "default", cpu := 4, ramGb := 16, diskGb := 75, milliCentsPerHour := 4 * rate },
    aliases := #["medium"], runnerLabel := "lean-4vcpu-ubuntu-2604" },
  { size := { name := "large", cpu := 8, ramGb := 32, diskGb := 100, milliCentsPerHour := 8 * rate },
    runnerLabel := "lean-8vcpu-ubuntu-2604", memoryMiB := some 32768 },
  { size := { name := "xlarge", cpu := 16, ramGb := 64, diskGb := 150, milliCentsPerHour := 16 * rate },
    runnerLabel := "lean-16vcpu-ubuntu-2604", memoryMiB := some 65536 },
  { size := { name := "lean-24vcpu", cpu := 24, ramGb := 96, diskGb := 175, milliCentsPerHour := 24 * rate },
    runnerLabel := "lean-24vcpu-ubuntu-2604" },
  { size := { name := "2xlarge", cpu := 32, ramGb := 96, diskGb := 200, milliCentsPerHour := 32 * rate },
    runnerLabel := "lean-32vcpu-ubuntu-2604", memoryMiB := some 98304 },
  -- General-purpose ARM64 profiles backed by Attack Compute, priced at 0: its owner grants
  -- lean.ci the credits, so nobody pays for these VMs. A zero-cost machine is never refused by
  -- a daily cap; lean.ci's own ARM64 machine count and daily credit limits bound them.
  { size := { name := "arm64-large", cpu := 8, ramGb := 32, diskGb := 100, milliCentsPerHour := 0 },
    runnerLabel := "lean-8vcpu-ubuntu-2404-arm64", arch := "aarch64",
    memoryMiB := some 32768,
    supportsExtend := false, supportsStopResume := false, supportsSnapshots := false },
  { size := { name := "arm64-2xlarge", cpu := 32, ramGb := 128, diskGb := 200, milliCentsPerHour := 0 },
    runnerLabel := "lean-32vcpu-ubuntu-2404-arm64", arch := "aarch64",
    memoryMiB := some 131072,
    supportsExtend := false, supportsStopResume := false, supportsSnapshots := false }
]

/-- The profiles at the default rate: shapes, labels and default prices. -/
def leanciProfiles : Array LeanciProfile := leanciProfilesAt leanciDefaultMilliCentsPerVcpuHour

def leanciProfile? (size : String) (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) :
    Option LeanciProfile :=
  (leanciProfilesAt rate).find? (fun p => p.size.name == size || p.aliases.contains size || p.runnerLabel == size)

/-- Target guest architecture of a managed machine (`aarch64` or `x86_64`). -/
def managedMachineArch (provider size : String) : String :=
  if provider == "leanci" then
    (leanciProfile? size).map (·.arch) |>.getD "x86_64"
  else "x86_64"

def leanciProfileSupportsExtend (size : String) : Bool :=
  (leanciProfile? size).map (·.supportsExtend) |>.getD true

def leanciProfileSupportsStopResume (size : String) : Bool :=
  (leanciProfile? size).map (·.supportsStopResume) |>.getD true

def leanciProfileSupportsSnapshots (size : String) : Bool :=
  (leanciProfile? size).map (·.supportsSnapshots) |>.getD true

/-- Orb caps leases at 720 minutes although lean.ci accepts up to 86,400 s.
    Rounded up to whole cents, like every provider's quote. -/
def leanciQuoteCents (size : String) (ttlMinutes : UInt64)
    (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) : Result UInt64 := do
  if ttlMinutes < 5 || ttlMinutes > 720 then throw { code := "provider_invalid_ttl" }
  let some profile := leanciProfile? size rate | throw { code := "provider_invalid_size" }
  return (profile.size.milliCentsPerHour * ttlMinutes + 59999) / 60000

def leanciMaxBootableMemoryMiB : UInt64 := 107520

def leanciArm64MaxBootableMemoryMiB : UInt64 := 131072

def leanciValidMemoryMiB (value : UInt64) (arch : String := "x86_64") : Bool :=
  let ceiling := if arch == "aarch64" then leanciArm64MaxBootableMemoryMiB else leanciMaxBootableMemoryMiB
  4096 ≤ value && value ≤ ceiling && value % 1024 == 0

private def isUuid (s : String) : Bool :=
  s.length == 36 && s.toList.all (fun c => c == '-' || c.isDigit || ('a' ≤ c && c ≤ 'f'))

def leanciSpawnBody (spec : SpawnSpec) : Result JVal := do
  let some profile := leanciProfile? spec.size | throw { code := "provider_invalid_size" }
  let maxTtl : UInt64 := if profile.arch == "aarch64" then 43200 else 86400
  if spec.ttlSeconds < 60 || spec.ttlSeconds > maxTtl then throw { code := "provider_invalid_ttl" }
  if profile.arch == "aarch64" then
    if let some reqMem := spec.memoryMiB then
      if profile.memoryMiB != some reqMem then throw { code := "provider_invalid_memory" }
  let memory := spec.memoryMiB.orElse (fun _ => profile.memoryMiB)
  if let some value := memory then
    if !leanciValidMemoryMiB value profile.arch then throw { code := "provider_invalid_memory" }
  let mut fields : Array (String × JVal) := #[
    ("name", .str spec.name), ("runner_label", .str profile.runnerLabel),
    ("ttl_secs", JVal.uint64 spec.ttlSeconds)]
  if let some value := memory then fields := fields.push ("memory_mib", JVal.uint64 value)
  if !spec.repo.isEmpty then fields := fields.push ("repo", .str spec.repo)
  -- Core's two base-image names mean a fresh VM. Anything else must be a
  -- snapshot ID: booting fresh when a restore was asked for would be silent data loss.
  if isUuid spec.fromSnapshot then
    if !profile.supportsSnapshots then throw { code := "provider_snapshot_not_supported" }
    fields := fields.push ("snapshot_id", .str spec.fromSnapshot)
  else if !(#["", "orb-node-base", "provider-default"].contains spec.fromSnapshot) then
    throw { code := "provider_snapshot_id_required" }
  return .obj fields

/-- A queued VM's place and estimated seconds until boot: `vm.queue.position`
    (1 = next) and `vm.queue.eta_secs`, which lean.ci (#91) sets only while the VM is
    `queued`. `eta_secs` is null when no engine can ever fit the VM, so a position
    without an ETA means "can't fit on any engine". Both are absent on a deployment
    before #91. -/
def leanciQueueInfo (vm : JVal) : Option Nat × Option Nat :=
  let queue := (vm.field? "queue").getD .null
  (queue.fieldNat? "position", queue.fieldNat? "eta_secs")

private def leanciMachine (body : JVal) : Result Machine := do
  let vm := (body.field? "vm").getD body
  let id := (vm.fieldStr? "id").getD ""
  if id.trimAscii.toString.isEmpty then throw { code := "provider_missing_machine_id" }
  let (position, eta) := leanciQueueInfo vm
  return {
    providerId := id
    name := (vm.fieldStr? "name").getD ""
    state := (vm.fieldStr? "status").getD "unknown"
    queuePosition := position
    etaSecs := eta
    error := (vm.fieldStr? "error").getD "" }

private def vmPath (id : String) : String := "/vms/" ++ urlEncodeComponent id

private def leanciSnapshot (item : JVal) : Option (String × Snapshot) := do
  let id ← item.fieldStr? "id"
  let label := ((item.fieldStr? "label").filter (!·.isEmpty)).getD id
  some (id, { name := label, status := (item.fieldStr? "status").getD "unknown", sizeBytes := item.fieldUInt64? "size_bytes" })

private def leanciSnapshots (transport : Transport) : IO (Result (Array (String × Snapshot))) := do
  match ← call transport { method := "GET", path := "/vms/snapshots" } with
  | .error e => return .error e
  | .ok body =>
    let some items := body.fieldArr? "snapshots" | return .error { code := "provider_invalid_snapshot_list" }
    let parsed := items.filterMap leanciSnapshot
    -- A malformed entry is an error, never a silently shorter list.
    if parsed.size != items.size then return .error { code := "provider_invalid_snapshot_list" }
    return .ok parsed

/-- Whether lean.ci's pool can ever boot `cpu` vCPUs with `memory` MiB of the
    `label` profile, busy or not: at least one engine online, the label known, the
    vCPUs within one engine's total and the RAM within the per-VM ceiling. One
    engine's total is `pool.total_vcpus / online_engines`, raised to the free vCPUs
    of its emptiest engine (never more than its total). `none` when the reply
    predates `pool.total_vcpus`. -/
def leanciFitsPool? (label : String) (cpu : Nat) (memory : UInt64) (body : JVal) : Option Bool := do
  let pool ← body.field? "pool"
  let engines ← pool.fieldUInt64? "online_engines"
  let total ← pool.fieldUInt64? "total_vcpus"
  if engines == 0 then return false
  let largestFree := (((pool.field? "largest_single_vm").bind (·.fieldUInt64? "vcpus"))).getD 0
  let engineVcpus := max (total / engines) largestFree
  let ceiling := min leanciMaxBootableMemoryMiB
    ((((body.field? "limits").bind (·.field? "memory_mib")).bind (·.fieldUInt64? "max")).getD leanciMaxBootableMemoryMiB)
  let known := ((body.fieldArr? "profiles").getD #[]).any (·.fieldStr? "runner_label" == some label)
  return known && cpu.toUInt64 ≤ engineVcpus && memory ≤ ceiling

def leanciEverBootable? (profile : LeanciProfile) (body : JVal) : Option Bool :=
  if profile.arch == "aarch64" then some false
  else
    leanciFitsPool? profile.runnerLabel profile.size.cpu
      (profile.memoryMiB.getD (profile.size.ramGb.toUInt64 * 1024)) body

/-- Reasons a size the pool can boot is refused now only because engines are busy;
    lean.ci queues such a VM (`queued`, its `pending_spawns`) until one has room. The
    workspace quota (`quota_vcpus`) is not one: lean.ci refuses that create with 429. -/
def leanciWaitableReasons : Array String :=
  #["pool_vcpus", "pool_memory", "profile_not_bootable", "no_schedulable_vcpus", "largest_bootable_memory_mib"]

/-- Capacity for one request, from `GET /vms/capabilities`. Pool exhaustion and a
    profile that cannot boot now are `saturated`; a reply this client cannot
    interpret is `unknown`, which admission rejects. -/
private def leanciOvhAvailabilityNow (spec : SpawnSpec) (body : JVal) : Availability :=
  let pool := (body.field? "pool").getD .null
  let effective := (body.field? "effective").getD .null
  match pool.fieldUInt64? "online_engines", effective.fieldUInt64? "schedulable_vcpus" with
  | some engines, some vcpus =>
    if engines == 0 then { status := .saturated, reason := "no_online_engines" }
    else if vcpus == 0 then { status := .saturated, reason := "no_schedulable_vcpus" }
    else match leanciProfile? spec.size with
      | none => { status := .unknown, reason := "provider_invalid_size" }
      | some profile =>
        let bootable := (effective.field? "largest_bootable_vm").getD .null
        let memory := (spec.memoryMiB.orElse (fun _ => profile.memoryMiB)).getD (profile.size.ramGb.toUInt64 * 1024)
        -- `managed_sizes` (x86 engines only) is preferred. When its entry is
        -- smaller than this size's RAM (a lean.ci that still lists `large` at
        -- 16 GiB), the label's own profile, launchable at that RAM, answers instead.
        let profileEntry := (((body.fieldArr? "profiles").getD #[]).find?
          (·.fieldStr? "runner_label" == some profile.runnerLabel)).map (·, "default_memory_mib")
        let covers : JVal × String → Bool := fun (item, field) =>
          memory ≤ (item.fieldUInt64? field).getD 0
        let chosen : Option JVal × String := match body.field? "managed_sizes" with
          | some _ =>
            let managed := (((body.fieldArr? "managed_sizes").getD #[]).find? (fun (item : JVal) =>
              item.fieldStr? "size" == some profile.size.name &&
              item.fieldStr? "runner_label" == some profile.runnerLabel &&
              item.fieldUInt64? "vcpus" == some profile.size.cpu.toUInt64)).map (·, "memory_mib")
            match managed, profileEntry with
            | some m, some p => if !covers m && covers p then (some p.1, p.2) else (some m.1, m.2)
            | some m, none => (some m.1, m.2)
            | none, _ => (none, "memory_mib")
          | none => (profileEntry.map (·.1), "default_memory_mib")
        let (entry, memoryField) := chosen
        let memoryCeiling := min leanciMaxBootableMemoryMiB
          (((body.fieldUInt64? "largest_bootable_memory_mib").orElse
            (fun _ => effective.fieldUInt64? "largest_bootable_memory_mib")).getD leanciMaxBootableMemoryMiB)
        match entry with
        | some item =>
          let raw := (item.fieldStr? "blocking_reason").getD ""
          let reason := if #["no_online_engines", "quota_vcpus", "pool_vcpus", "pool_memory"].contains raw then raw else "profile_not_bootable"
          if memory > memoryCeiling then { status := .saturated, reason := "largest_bootable_memory_mib" }
          else if profile.size.cpu.toUInt64 > vcpus then { status := .saturated, reason := "pool_vcpus" }
          else if let some poolMemory := effective.fieldUInt64? "schedulable_memory_mib" then
            if memory > poolMemory then { status := .saturated, reason := "pool_memory" }
            else match item.fieldUInt64? "max_launchable_now" with
              | some 0 => { status := .saturated, reason }
              | some _ =>
                let defaultMemory := (item.fieldUInt64? memoryField).getD (profile.size.ramGb.toUInt64 * 1024)
                if memory ≤ defaultMemory then { status := .available }
                else match bootable.fieldUInt64? "vcpus", bootable.fieldUInt64? "memory_mib" with
                  | some cpu, some ram =>
                    if profile.size.cpu.toUInt64 ≤ cpu && memory ≤ ram then { status := .available }
                    else { status := .unknown, reason := "custom_memory_capacity_unknown" }
                  | _, _ => { status := .unknown, reason := "custom_memory_capacity_unknown" }
              | none => { status := .unknown, reason := "capabilities_incomplete" }
          else { status := .unknown, reason := "capabilities_incomplete" }
        | none => { status := .unknown, reason := "capabilities_incomplete" }
  | _, _ => { status := .unknown, reason := "capabilities_incomplete" }

def leanciAvailabilityNow (spec : SpawnSpec) (body : JVal) : Availability :=
  if let some profile := leanciProfile? spec.size then
    if profile.arch == "aarch64" then
      let entry := ((body.fieldArr? "arm64_profiles").getD #[]).find? (fun item =>
        item.fieldStr? "size" == some profile.size.name ||
        item.fieldStr? "runner_label" == some profile.runnerLabel)
      match entry with
      | some item =>
        if item.fieldBool? "ready" == some true then
          match item.fieldUInt64? "max_launchable_now" with
          | some 0 =>
            { status := .saturated, reason := (item.fieldStr? "blocking_reason").getD "pool_vcpus" }
          | _ => { status := .available }
        else
          { status := .saturated, reason := (item.fieldStr? "unavailable_reason").getD "arm64_profile_not_ready" }
      | none => { status := .unknown, reason := "arm64_profile_unavailable" }
    else
      leanciOvhAvailabilityNow spec body
  else
    { status := .unknown, reason := "provider_invalid_size" }

/-- Capacity for one request. A size that cannot boot now only because the engines
    are busy, which the pool can boot and the workspace quota allows, is `degraded`
    with reason `waits_for_capacity`: a spawn of it is accepted and waits in lean.ci's
    queue (`ManagedProvisioning.CapacityWait`). Everything else is
    `leanciAvailabilityNow`. -/
def leanciAvailabilityOf (spec : SpawnSpec) (body : JVal) : Availability :=
  let now := leanciAvailabilityNow spec body
  if now.status != .saturated || !leanciWaitableReasons.contains now.reason then now
  else match leanciProfile? spec.size with
    | none => now
    | some profile =>
      if profile.arch == "aarch64" then now
      else
        let memory := (spec.memoryMiB.orElse (fun _ => profile.memoryMiB)).getD (profile.size.ramGb.toUInt64 * 1024)
        let quotaOk := match (body.field? "quota").bind (·.fieldUInt64? "available_vcpus") with
          | some free => profile.size.cpu.toUInt64 ≤ free
          | none => true
        if quotaOk && leanciFitsPool? profile.runnerLabel profile.size.cpu memory body == some true then
          { status := .degraded, reason := "waits_for_capacity" }
        else now

/-- A size's live state in the catalogue: `available_now`, or `waits_for_capacity`
    when the pool can boot it but no engine has room for it now (CI holds most of
    each engine's vCPUs). Spawning a waiting size waits in
    lean.ci's queue (`ManagedProvisioning.CapacityWait`). -/
inductive LeanciCapacity where
  | availableNow
  | waitsForCapacity
  deriving Repr, BEq

def LeanciCapacity.wire : LeanciCapacity → String
  | .availableNow => "available_now"
  | .waitsForCapacity => "waits_for_capacity"

/-- Every size the pool can ever boot, each with its live state. A reply without
    `pool.total_vcpus` (an older lean.ci) lists only the sizes available now. -/
def leanciCatalogProfiles (body : JVal) (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) :
    Array (LeanciProfile × LeanciCapacity) :=
  (leanciProfilesAt rate).filterMap fun profile =>
    let now := (leanciAvailabilityOf
      { name := "", size := profile.size.name, ttlSeconds := 300, idempotencyKey := "" } body).status == .available
    if now then some (profile, .availableNow)
    else if leanciEverBootable? profile body == some true then some (profile, .waitsForCapacity)
    else none

/-- Boat's largest size is 16 vCPU / 32 GB: a lean.ci request within that can fall
    back to Boat after a short wait; a larger one (`xlarge` at 64 GB, `lean-24vcpu`,
    `2xlarge`, or more than 32 GB asked) only waits in lean.ci's queue. -/
def leanciBoatMatchable (size : String) (memoryMiB : Option UInt64 := none) : Bool :=
  match leanciProfile? size with
  | none => false
  | some profile =>
    let memory := (memoryMiB.orElse (fun _ => profile.memoryMiB)).getD (profile.size.ramGb.toUInt64 * 1024)
    profile.arch == "x86_64" && profile.size.cpu ≤ 16 && memory ≤ 32 * 1024

private def boundedNatOf (raw? : Option String) (default lo hi : Nat) : Nat :=
  match (raw?.bind (·.trimAscii.toString.toNat?)) with
  | some n => if lo ≤ n && n ≤ hi then n else default
  | none => default

/-- The longest a spawn waits in lean.ci's queue, in minutes:
    `SANDBOXED_MANAGED_LEANCI_MAX_WAIT_MINUTES` (1..720, default 30). A spawn's own
    `max_wait_minutes` overrides it within the same bounds. -/
def leanciMaxWaitMinutesOf (raw? : Option String) : Nat := boundedNatOf raw? 30 1 720

/-- How long a spawn Boat can match waits in lean.ci's queue before Orb cancels it
    and rents from Boat: `SANDBOXED_MANAGED_LEANCI_FALLBACK_AFTER_SECS` (10..3600,
    default 180). -/
def leanciFallbackAfterSecsOf (raw? : Option String) : Nat := boundedNatOf raw? 180 10 3600

private def capabilitiesQuery (spec : SpawnSpec) : String :=
  if isUuid spec.fromSnapshot then "?snapshot_id=" ++ urlEncodeComponent spec.fromSnapshot
  else if !spec.repo.isEmpty then "?repo=" ++ urlEncodeComponent spec.repo
  else ""

/-- 20 s cache keyed by the warm-image query. Only successful replies are cached. -/
def leanciCapabilities (transport : Transport) (cache : LeanciCapabilityCache)
    (nowMs : IO Nat) (spec : SpawnSpec) : IO (Result JVal) := do
  let query := capabilitiesQuery spec
  let now ← nowMs
  if let some (_, _, body) := (← cache.get).find? (fun (key, stamp, _) => key == query && now < stamp + 20000) then
    return .ok body
  match ← call transport { method := "GET", path := "/vms/capabilities" ++ query } with
  | .error e => return .error e
  | .ok body =>
    cache.modify fun entries => (entries.filter (fun (key, stamp, _) => key != query && now < stamp + 20000)).push (query, now, body)
    return .ok body

/-- Whether this lean.ci deployment extends a running VM: `lifecycle.extend` of
    `GET /vms/capabilities`. Absent block (a deployment before lean.ci#35) = no. -/
def leanciSupportsExtend (capabilities : JVal) : Bool :=
  ((capabilities.field? "lifecycle").bind (·.fieldBool? "extend")) == some true

/-- Whether this lean.ci deployment parks a VM with its rootfs kept and resumes it
    in place: `lifecycle.stop_keeps_disk` and `lifecycle.resume` of
    `GET /vms/capabilities`. Absent block (a deployment before lean.ci#38) = no. -/
def leanciSupportsStopResume (capabilities : JVal) : Bool :=
  let lifecycle := capabilities.field? "lifecycle"
  lifecycle.bind (·.fieldBool? "stop_keeps_disk") == some true &&
    lifecycle.bind (·.fieldBool? "resume") == some true

/-- `POST /vms/:id/stop {"keep_disk": true}` transitions a VM to `parked`. -/
def leanciStopRequest (id : String) : Request := {
  method := "POST"
  path := vmPath id ++ "/stop"
  body := some (.obj #[("keep_disk", .bool true)])
  timeoutMs := 330000
}

/-- `POST /vms/:id/resume {"ttl_secs": N}` boots a parked VM in place under the same ID. -/
def leanciResumeRequest (id : String) (spec : SpawnSpec) : Request := {
  method := "POST"
  path := vmPath id ++ "/resume"
  body := some (.obj #[("ttl_secs", .nat spec.ttlSeconds.toNat)])
  idempotencyKey := spec.idempotencyKey
  timeoutMs := 120000
}

private def leanciResumeFailed (body : JVal) : Bool :=
  let vm := (body.field? "vm").getD body
  (vm.fieldStr? "status").getD "" == "parked" &&
    ((vm.fieldStr? "error").getD "").startsWith "resume failed:"

/-- `POST /vms/:id/extend {"ttl_secs": N}`, N seconds from now (60..=86400). The
    provider never shortens (`extended: false` with 200 when already covered) and
    caps total lifetime itself. No `Idempotency-Key`: a retry carries a new body. -/
def leanciExtendRequest (id : String) (ttlSeconds : UInt64) : Request := {
  method := "POST"
  path := vmPath id ++ "/extend"
  body := some (.obj #[("ttl_secs", JVal.uint64 ttlSeconds)])
}

/-- A `POST /vms` refused for lack of room is a capacity refusal, the same one a
    saturated `GET /vms/capabilities` gives (`provider_at_capacity`), so an unnamed
    spawn falls back to Boat. lean.ci answers 429 (`concurrency_cap_exceeded`, the
    workspace's vCPU quota) before it stores anything, and 503 (its proxy with no
    upstream, or an explicit `provider_at_capacity`) without a VM; either way no
    machine was created, so the refusal is definitive. -/
def leanciCreateRefusal (e : ProviderError) : ProviderError :=
  if e.status == 503 || e.status == 429 || e.code == "provider_at_capacity" then
    { e with status := 503, code := "provider_at_capacity" }
  else e

private def unsupported {α : Type} : IO (Result α) :=
  pure (.error { code := "provider_operation_unsupported" })

def leanci (transport : Transport) (cache : LeanciCapabilityCache := leanciCapabilityCache)
    (nowMs : IO Nat := IO.monoMsNow) (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) : Provider := {
  name := "leanci"
  readinessDeadlineSecs := 480
  isReady := fun s => s == "running"
  isStopped := fun s => #["stopped", "parked", "failed", "reaped", "deleted", "error"].contains s
  isQueued := fun s => s == "queued"
  quoteCents := fun size ttlMinutes => leanciQuoteCents size ttlMinutes rate
  supportsExtend := do
    match ← leanciCapabilities transport cache nowMs
        { name := "", size := "small", ttlSeconds := 300, idempotencyKey := "" } with
    | .ok body => return leanciSupportsExtend body
    | .error _ => return false
  supportsStopResume := do
    match ← leanciCapabilities transport cache nowMs
        { name := "", size := "small", ttlSeconds := 300, idempotencyKey := "" } with
    | .ok body => return leanciSupportsStopResume body
    | .error _ => return false
  resumeInPlace := true
  availability := fun spec => do
    match ← leanciCapabilities transport cache nowMs spec with
    | .error e => return .error e
    | .ok body => return .ok (leanciAvailabilityOf spec body)
  spawn := fun spec => do
    if spec.idempotencyKey.isEmpty then return .error { code := "provider_idempotency_key_required" }
    -- Core names snapshots by label; the API restores by ID. Resolve to a ready
    -- snapshot or refuse: a label that matches nothing must not boot a fresh VM.
    let spec ← if isUuid spec.fromSnapshot || #["", "orb-node-base", "provider-default"].contains spec.fromSnapshot
      then pure spec
      else match ← leanciSnapshots transport with
        | .error e => return .error e
        | .ok items =>
          match items.find? (fun (_, snap) => snap.name == spec.fromSnapshot && snap.status == "ready") with
          | some (id, _) => pure { spec with fromSnapshot := id }
          | none => return .error { status := 404, code := "provider_snapshot_missing" }
    match leanciSpawnBody spec with
    | .error e => return .error e
    | .ok body =>
      let request : Request := {
        method := "POST"
        path := "/vms"
        body := some body
        idempotencyKey := spec.idempotencyKey
        timeoutMs := 120000
      }
      match ← call transport request with
      | .error e => return .error (leanciCreateRefusal e)
      | .ok reply => return leanciMachine reply
  get := fun id => do
    match ← call transport { method := "GET", path := vmPath id } with
    | .error e => return .error e
    | .ok body => return leanciMachine body
  list := do
    match ← call transport { method := "GET", path := "/vms" } with
    | .error e => return .error e
    | .ok body =>
      let some items := body.fieldArr? "vms" | return .error { code := "provider_invalid_machine_list" }
      let mut out := #[]
      for item in items do
        match leanciMachine item with
        | .error e => return .error e
        | .ok machine => out := out.push machine
      return .ok out
  destroy := fun id => do
    match ← callUnit transport { method := "DELETE", path := vmPath id } with
    | .error e => if e.status == 404 then return .ok () else return .error e
    | .ok () => return .ok ()
  stop := fun id => do
    match ← callUnit transport (leanciStopRequest id) with
    | .error e => if e.status == 404 || e.status == 409 then return .ok () else return .error e
    | .ok () => return .ok ()
  resume := fun id spec => do
    if spec.idempotencyKey.isEmpty then return .error { code := "provider_idempotency_key_required" }
    if spec.ttlSeconds < 60 || spec.ttlSeconds > 86400 then return .error { code := "provider_invalid_ttl" }
    match ← call transport (leanciResumeRequest id spec) with
    | .error e => return .error e
    | .ok reply =>
      if leanciResumeFailed reply then return .error { code := "provider_resume_failed" }
      return leanciMachine reply
  fork := fun _ _ => unsupported
  extend := fun id ttlSeconds => callUnit transport (leanciExtendRequest id ttlSeconds)
  saveSnapshot := fun id name => do
    -- The server rejects other labels with 400; refuse before the 10-minute call.
    if name.isEmpty || name.length > 63 || !name.toList.all (fun c => c.isAlphanum || c == '-' || c == '_' || c == '.') then
      return .error { code := "provider_invalid_snapshot_label" }
    callUnit transport {
      method := "POST"
      path := vmPath id ++ "/snapshots"
      body := some (.obj #[("label", .str name)])
      timeoutMs := 630000
    }
  getSnapshot := fun name => do
    match ← leanciSnapshots transport with
    | .error e => return .error e
    | .ok items =>
      -- Labels are not unique and failed saves stay listed: prefer a ready one.
      let named := items.filter (fun (id, snap) => snap.name == name || id == name)
      match (named.find? (·.2.status == "ready")).orElse (fun _ => named[0]?) with
      | some (_, snap) => return .ok snap
      | none => return .error { status := 404, code := "provider_snapshot_missing" }
  listSnapshots := do return (← leanciSnapshots transport).map (·.map Prod.snd)
  deleteSnapshot := fun name => do
    match ← leanciSnapshots transport with
    | .error e => return .error e
    | .ok items =>
      -- Every entry carrying the label goes, including failed saves. A 409
      -- (still saving, or a VM is booting from it) is reported, not hidden.
      for (id, snap) in items do
        if snap.name == name || id == name then
          if let .error e ← callUnit transport { method := "DELETE", path := "/vms/snapshots/" ++ urlEncodeComponent id } then
            if e.status != 404 then return .error e
      return .ok ()
  -- `PUT /vms/:id/files` with base64 content; private by default (0600).
  writeFile := fun id path content => callUnit transport {
    method := "PUT"
    path := vmPath id ++ "/files"
    timeoutMs := 130000
    body := some (.obj #[("path", .str path),
      ("content_b64", .str (OrbBin.PosixExt.base64Encode content.toUTF8)), ("mode", .nat 0o600)])
  }
  -- Exec runs as root, so `sudo` in the shared bootstrap command is a no-op shim
  -- when the image does not ship it. A reply without an exit code that is not
  -- `ok` (timeout, guest unreachable) is a failure, never a silent success.
  exec := fun id command timeoutSecs => do
    let timeout := max 1 (min timeoutSecs 600)
    let script := sudoShim ++ command
    -- The server rejects an argument over 4096 bytes and waits max(t+30, 120) s
    -- for the guest; wait longer than that so its answer is not lost.
    if script.utf8ByteSize > 4096 then return .error { code := "provider_exec_command_too_long" }
    let request : Request := {
      method := "POST"
      path := vmPath id ++ "/exec"
      body := some (.obj #[("command", .arr #[.str "bash", .str "-c", .str script]),
        ("timeout_secs", .nat timeout.toNat), ("as_root", .bool true)])
      timeoutMs := (max (timeout + 30) 120 + 10) * 1000
    }
    match ← call transport request with
    | .error e => return .error e
    | .ok reply =>
      if reply.fieldBool? "ok" != some true && (reply.fieldInt? "exit_code").isNone then
        return .error { code := "provider_exec_failed" }
      return .ok reply
}

/-- lean.ci's declaration with its sizes priced at `rate` milli-cents per vCPU-hour. -/
def leanciDeclarationAt (rate : UInt64) : Declaration := {
  name := "leanci"
  displayName := "lean.ci"
  secretName := "LEANCI_API_KEY"
  apiBaseEnv := "LEANCI_API_URL"
  defaultApiBase := "https://api.lean.ci/v1"
  sizes := (leanciProfilesAt rate).map (·.size)
  readinessDeadlineSecs := 480
  bootstrapMode := .execSystemd
  supportsStopResume := false
  supportsSnapshots := true
  -- What is known without asking the provider. The live answer is discovered
  -- (`leanciSupportsExtend`): the lifecycle gate and the observed catalog use it.
  supportsExtend := false
  quoteCents := fun size ttlMinutes => leanciQuoteCents size ttlMinutes rate
  create := fun transport => leanci transport (rate := rate)
}

def leanciDeclaration : Declaration := leanciDeclarationAt leanciDefaultMilliCentsPerVcpuHour

end OrbCore.ManagedProvider
