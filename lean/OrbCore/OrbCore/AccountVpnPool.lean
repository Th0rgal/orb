import OrbCore.AccountVpnRoutes
import OrbCore.AirVpnTunnel

namespace OrbCore.AccountVpnPool

open Orb.AccountVpn OrbCore.AirVpnSettings OrbCore.AirVpnTunnel
open OrbCore.AccountVpnRoutes (Preference)
open OrbBin.PosixExt OrbBin.Sqlite

structure Gateway where
  port : UInt16
  revoked : IO.Ref Bool

structure Occupant where
  binding : Binding
  generation : Nat
  locks : List UInt32
  gateway : Gateway

structure Active where
  endpoint : Endpoint
  tunnel : Tunnel
  evidence : VerifiedTunnel
  occupants : List Occupant
  retiredLocks : List UInt32 := []

structure PoolState where
  active : List Active := []
  failures : Std.HashMap String (Nat × String) := {}

abbrev Pool := Std.Mutex PoolState

/-- Refusals that clear without an operator, with the seconds after which a
retry is worth it: another start holds the coordinator lock, AirVPN still
lists a closed session of the device, or another account occupies the exit.
Meanwhile a request can be served by another account. -/
def transientRetrySecs? : String → Option Nat
  | "vpn_coordinator_busy" => some 15
  | "airvpn_device_in_use" => some 180
  | "vpn_exit_in_use" => some 60
  | _ => none

private def unlock (locks : List UInt32) : IO Unit :=
  locks.forM fun fd => closeFdRaw fd.toInt32

/-- Every process coordinating through this directory holds an exclusive
lease on every address for the whole lifetime of a category's binding. -/
def lockExits (dir cat : String) (exits : List ExitAddress) : IO (Except String (List UInt32)) := do
  if dir.isEmpty || cat.isEmpty || cat.length > 128 || exits.isEmpty ||
      !cat.all (fun c => c.isAlphanum || c == '-' || c == '_') then return .error "invalid_vpn_binding"
  let mut locks := []
  for ip in exits.eraseDups do
    let suffix := match ip with
      | .v4 n => s!"4-{n}"
      | .v6 hi lo => s!"6-{hi}-{lo}"
    let fd ← flockExclusiveNb ((System.FilePath.mk dir) / s!"exit-{cat}-{suffix}.lock").toString
    if fd ≥ 0xFFFFFFFE then
      unlock locks
      return .error (if fd == 0xFFFFFFFE then "vpn_exit_in_use" else "vpn_coordinator_unavailable")
    locks := fd :: locks
  return .ok locks

private def drain (a : Active) : IO Unit := do
  for o in a.occupants do o.gateway.revoked.set true
  a.tunnel.stop
  for o in a.occupants do unlock o.locks
  unlock a.retiredLocks

/-- Retire a tunnel that stopped or had its underlying AirVPN secret replaced or
deleted. Nothing starts another tunnel before an account's next request or a
retry, so every occupant on it is told it stopped. -/
private def retire (t : Active) : Std.AtomicT PoolState IO Unit := do
  drain t
  for o in t.occupants do
    modify fun state => { state with
      failures := state.failures.insert o.binding.account (o.generation, "vpn_tunnel_stopped") }

/-- Commit an admin credential change under the admission lock and retire
the children using the previous secret before accepting another request. -/
def saveSecret (pool : Pool) : SaveSecret := fun root secret value => pool.atomically do
  let active := (← get).active
  let (affected, keep) := active.partition fun t => match secret with
    | .apiKey => true
    | .device device => t.endpoint.device == device
  if !affected.isEmpty && (← OrbCore.Managed.openAirVpnSecret root secret).toOption == some value then
    return .ok ()
  if let .error e ← OrbCore.Managed.sealAirVpnSecret root secret value then return .error e
  for t in affected do retire t
  modify fun state => { state with active := keep }
  return .ok ()

/-- Delete an admin credential under the admission lock and drain any running
tunnels using it before releasing the pool lock. -/
def deleteSecret (pool : Pool) : DeleteSecret := fun root secret => pool.atomically do
  let active := (← get).active
  let (affected, keep) := active.partition fun t => match secret with
    | .apiKey => true
    | .device device => t.endpoint.device == device
  if let .error e ← OrbCore.Managed.deleteAirVpnSecret root secret then return .error e
  for t in affected do retire t
  modify fun state => { state with active := keep }
  return .ok ()

/-- Non-secret summary of currently verified Orb WireGuard tunnels and occupant counts. -/
def activeTunnels (pool : Pool) : IO (Array OrbBin.Json.JVal) := pool.atomically do
  let mut out := #[]
  for t in (← get).active do
    if !(← t.tunnel.exited) && !t.occupants.isEmpty then
      let accounts := (t.occupants.map (·.binding.account)).eraseDups.length
      let exits := t.evidence.exits.toArray.map fun ip => OrbBin.Json.JVal.str (OrbCore.AirVpnObservation.formatExit ip)
      out := out.push (.obj #[
        ("device", .str t.endpoint.device),
        ("country", .str t.evidence.country),
        ("server", .str t.evidence.server),
        ("exits", .arr exits),
        ("accounts", .num (toString accounts))
      ])
  return out

/-- On a shared transport, existing streams can outlive a preference change.
Hold the old exit leases until the last occupant drains the transport. -/
private def detach (active : List Active) (account : String) : IO (List Active) := do
  let mut keep := []
  for t in active do
    let (leaving, others) := t.occupants.partition (fun o => o.binding.account == account)
    for o in leaving do o.gateway.revoked.set true
    if leaving.isEmpty then keep := t :: keep
    else if others.isEmpty then drain t
    else keep := { t with occupants := others, retiredLocks := t.retiredLocks ++ leaving.flatMap (·.locks) } :: keep
  return keep.reverse

def savePreference (pool : Pool) (db : SqliteDb) (account : String) (country? : Option String)
    (configure? : Option (Bool → IO (Except String Unit)) := none) :
    IO (Except String Unit) := pool.atomically do
  let .ok before ← AccountVpnRoutes.read db account | return .error "vpn_route_store_unavailable"
  if country?.isSome then
    if let some configure := configure? then
      if let .error e ← configure true then return .error e
  if let .error e ← AccountVpnRoutes.set db account country? then return .error e
  if before.map (·.country) != country? then
    let active ← detach (← get).active account
    modify fun state => { state with active, failures := state.failures.erase account }
  if country?.isNone then
    if let some configure := configure? then
      if let .error e ← configure false then return .error e
  return .ok ()

private def install (dir : String) (db : SqliteDb) (account cat : String) (pref : Preference)
    (t : Active) (others : List Active) : IO (Except String (Active × Gateway)) := do
  let ready := (t :: others).flatMap (fun a => a.occupants.map (·.binding))
  let binding : Binding := ⟨account, cat, t.evidence.country, t.evidence.exits⟩
  if (admit pref.country binding ready).isNone then return .error "vpn_exit_in_use"
  let locks ← match ← lockExits dir cat binding.exits with
    | .ok locks => pure locks
    | .error e => return .error e
  if let .error e ← AccountVpnRoutes.rememberServer db account pref t.evidence.server then
    unlock locks
    return .error e
  let gateway : Gateway := ⟨t.tunnel.port, ← IO.mkRef false⟩
  return .ok ({ t with occupants := ⟨binding, pref.generation, locks, gateway⟩ :: t.occupants }, gateway)

/-- Recheck the credential's saved generation while serializing local admission.
Each selected listener belongs to a running process with fresh exit evidence. -/
private def allocateLocked (root dir : String) (db : SqliteDb) (account provider : String)
    (pref : Preference) : Std.AtomicT PoolState IO (Except String Gateway) := do
  let .ok current ← AccountVpnRoutes.read db account | return .error "vpn_route_store_unavailable"
  let some current := current | return .error "vpn_route_changed"
  if current.generation != pref.generation || current.country != pref.country then
    return .error "vpn_route_changed"
  if dir.isEmpty then return .error "vpn_coordinator_unconfigured"
  let cat := canonicalCategory provider
  let mut available := (← get).active
  -- Reusing a socket after its binding changed would also keep old streams alive.
  for t in available do
    if let some o := t.occupants.find? (fun o => o.binding.account == account) then
      if o.generation == pref.generation && o.binding.category == cat then
        if (← t.tunnel.verify root t.endpoint.server pref.country) == some t.evidence then
          return .ok o.gateway
        retire t
        available := available.filter (fun a => a.tunnel.port != t.tunnel.port)
      else
        available ← detach available account
      modify fun state => { state with active := available }
  let req : Request := ⟨account, cat, pref.country, some current.preferredServer⟩
  let configured := (← endpoints root).filter (fun e => e.country == pref.country)
  let running := (available.filter (fun a => a.endpoint.country == pref.country)).map (·.endpoint)
  let candidates := serverOrder (·.server) req.preferredServer
    (running ++ configured.filter (fun e => !running.any (fun r => r.device == e.device)))
  let mut startupBlocked : Option String := none
  let mut failure := "vpn_no_compatible_profile"
  for endpoint in candidates do
    if let some t := available.find? (fun a => a.endpoint.device == endpoint.device) then
      let ready := available.flatMap (fun a => a.occupants.map (·.binding))
      if (choose req ready [t.evidence]).isNone then
        -- Another account of this category holds this exit. Try the next profile; if none is
        -- left the answer is that the exit is in use, not that a profile is missing.
        if failure == "vpn_no_compatible_profile" then failure := "vpn_exit_in_use"
        continue
      let others := available.filter (fun a => a.tunnel.port != t.tunnel.port)
      if (← t.tunnel.verify root endpoint.server pref.country) == some t.evidence then
        match ← install dir db account cat pref t others with
        | .ok (active, gateway) =>
          modify fun state => { state with active := active :: others }
          return .ok gateway
        | .error e => failure := e
        continue
      retire t
      available := others
      modify fun state => { state with active := available }
      if !configured.contains endpoint then continue
    if startupBlocked.isSome then continue
    let .ok bytes ← OrbNetLeaf.Crypto.randBytes 2 | return .error "vpn_port_unavailable"
    let port := (20000 + ((bytes[0]!.toNat * 256 + bytes[1]!.toNat) % 40000)).toUInt16
    match ← startVerified root dir endpoint.device endpoint.server endpoint.country port with
    | .error e =>
      if e == "airvpn_session_limit" || e == "vpn_coordinator_busy" then startupBlocked := some e
      failure := e
    | .ok (tunnel, verified) =>
      let active : Active := { endpoint, tunnel, evidence := verified, occupants := [] }
      match ← install dir db account cat pref active available with
      | .ok (admitted, gateway) =>
        modify fun state => { state with active := admitted :: available }
        return .ok gateway
      | .error e =>
        tunnel.stop
        failure := e
  return .error (startupBlocked.getD failure)

/-- Keep the last verification outcome with the live pool. It expires when a
preference changes or Core restarts. A delayed request cannot replace a newer outcome. -/
def allocateGateway (pool : Pool) (root dir : String) (db : SqliteDb) (account provider : String)
    (pref : Preference) : IO (Except String Gateway) := pool.atomically do
  let result ← allocateLocked root dir db account provider pref
  match result with
  | .ok _ => modify fun state => { state with failures := state.failures.erase account }
  | .error "vpn_route_changed" | .error "vpn_route_store_unavailable" => pure ()
  | .error reason =>
    modify fun state => { state with failures := state.failures.insert account (pref.generation, reason) }
  return result

def allocate (pool : Pool) (root dir : String) (db : SqliteDb) (account provider : String)
    (pref : Preference) : IO (Except String UInt16) := do
  return (← allocateGateway pool root dir db account provider pref).map (·.port)

/-- Exits a provider category needs in a country, and how many it can have there. Accounts of one
category never share an exit, so each enabled account routed to `country` needs its own; two device
profiles on one server share its exit, so only distinct configured servers count. `accounts` are the
enabled accounts as `(id, providerType)`. -/
def exitDemand (root : String) (db : SqliteDb) (accounts : Array (String × String))
    (category country : String) : IO (Nat × Nat) := do
  let mut needed := 0
  for (id, providerType) in accounts do
    if canonicalCategory providerType == category then
      if let .ok (some p) ← AccountVpnRoutes.read db id then
        if p.country == country then needed := needed + 1
  let servers := (((← endpoints root).filter (·.country == country)).map (·.server)).eraseDups
  return (needed, servers.length)

/-- Sentence added to an exit refusal when the country has fewer servers than accounts need, empty
otherwise. -/
def exitShortageNote (needed configured : Nat) (country : String) : String :=
  if needed ≤ configured then ""
  else
    let servers := if configured == 1 then "1 server is" else s!"{configured} servers are"
    s!"{needed} accounts of this provider use {country}, and each needs its own exit, but only {servers} configured for {country}. Import a device profile for another {country} server in AirVPN Settings, or move one account to another country."

def resolve (pool? : Option Pool) (store : OrbCore.Store.CoreStore) (dir account : String) :
    OrbBin.HttpClient.ResolveTransport :=
  AccountVpnRoutes.resolve store.missionsDb account fun pref => do
    let some pool := pool? | return .error "vpn_coordinator_unavailable"
    let some record ← OrbCore.Store.getAIProvider? store account | return .error "vpn_credential_owner_unknown"
    allocate pool store.rootDir dir store.missionsDb record.id record.providerType pref

def shutdown (pool : Pool) : IO Unit := pool.atomically do
  for t in (← get).active do drain t
  set ({} : PoolState)

end OrbCore.AccountVpnPool
