/-
Implemented-provider registry. Add an adapter's declaration here once; resolution,
quotes and catalog capabilities all consume the same entry. A known provider name
without an entry remains unimplemented, never a synthetic successful machine.
-/
import OrbCore.ManagedProviderBoat
import OrbCore.ManagedProviderLeanci
import OrbCore.ManagedProviderColab

namespace OrbCore.ManagedProvider

open OrbBin.Json

/-- The registry with lean.ci priced at `rate` (`leanciMilliCentsPerVcpuHour`). -/
def registryAt (rate : UInt64) : Array Declaration :=
  #[boatDeclaration, leanciDeclarationAt rate, colabDeclaration]

/-- The registry with lean.ci priced at the default rate. -/
def registry : Array Declaration := registryAt leanciDefaultMilliCentsPerVcpuHour

def declaration? (name : String) (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) :
    Option Declaration :=
  (registryAt rate).find? (·.name == name)

def quote (provider size : String) (ttlMinutes : UInt64)
    (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) : Result UInt64 := do
  let some entry := declaration? provider rate
    | throw { code := "managed_provider_not_implemented" }
  entry.quoteCents size ttlMinutes

def publicProviderId (provider id : String) : String :=
  match declaration? provider with
  | some entry => entry.publicId id
  | none => id

def sizeJson (size : Size) : JVal := .obj #[
  ("size", .str size.name),
  ("cpu", .nat size.cpu),
  ("ram_gb", .nat size.ramGb),
  ("disk_gb", .nat size.diskGb),
  ("usd_per_hour", .num (toString (size.milliCentsPerHour.toNat / 100000) ++ "." ++
    String.ofList (List.replicate (5 - (toString (size.milliCentsPerHour.toNat % 100000)).length) '0') ++
    toString (size.milliCentsPerHour.toNat % 100000)))
]

/-- Catalog fields of `provider`. A lean.ci catalog observed from `capabilities`
    lists every size its pool can ever boot, each with `capacity`: `available_now`
    or `waits_for_capacity` (`LeanciCapacity`). Without an observation, sizes carry
    no `capacity`: their live state is unknown. -/
def catalogFields (provider : String) (capabilities : Option JVal := none)
    (rate : UInt64 := leanciDefaultMilliCentsPerVcpuHour) : Array (String × JVal) :=
  match declaration? provider rate with
  | none => #[
      ("implemented", .bool false), ("supports_snapshots", .bool false),
      ("supports_free_stop", .bool false), ("supports_extend", .bool false),
      ("readiness_deadline_secs", .null), ("bootstrap_mode", .null), ("sizes", .arr #[])]
  | some entry => #[
      ("implemented", .bool true), ("supports_snapshots", .bool entry.supportsSnapshots),
      ("supports_free_stop", .bool (entry.supportsStopResume ||
        (provider == "leanci" && (capabilities.map leanciSupportsStopResume).getD false))),
      ("supports_extend", .bool (entry.supportsExtend ||
        (provider == "leanci" && (capabilities.map leanciSupportsExtend).getD false))),
      ("readiness_deadline_secs", JVal.uint64 entry.readinessDeadlineSecs),
      ("bootstrap_mode", .str (match entry.bootstrapMode with
        | .execSystemd => "exec_systemd" | .execSupervised => "exec_supervised")),
      ("sizes", .arr (match provider, capabilities with
        | "leanci", some body => (leanciCatalogProfiles body rate).map (fun (profile, capacity) =>
            (((sizeJson profile.size).setField "arch" (.str profile.arch)).setField
              "lifecycle" (.obj #[
                ("supports_extend", .bool profile.supportsExtend),
                ("supports_free_stop", .bool profile.supportsStopResume),
                ("supports_snapshots", .bool profile.supportsSnapshots)
              ])).setField "capacity" (.str capacity.wire))
        | "leanci", none => (leanciProfilesAt rate).map (fun profile =>
            ((sizeJson profile.size).setField "arch" (.str profile.arch)).setField
              "lifecycle" (.obj #[
                ("supports_extend", .bool profile.supportsExtend),
                ("supports_free_stop", .bool profile.supportsStopResume),
                ("supports_snapshots", .bool profile.supportsSnapshots)
              ]))
        | _, _ => entry.sizes.map sizeJson))]

def catalogFieldsObserved (provider : String) (transport : Transport)
    (cache : LeanciCapabilityCache := leanciCapabilityCache) (nowMs : IO Nat := IO.monoMsNow)
    : IO (Array (String × JVal)) := do
  let rate ← leanciMilliCentsPerVcpuHour
  if provider != "leanci" then return catalogFields provider (rate := rate)
  match ← leanciCapabilities transport cache nowMs
      { name := "", size := "small", ttlSeconds := 300, idempotencyKey := "" } with
  | .ok body => return catalogFields provider (some body) rate
  | .error _ => return catalogFields provider (rate := rate)

end OrbCore.ManagedProvider
