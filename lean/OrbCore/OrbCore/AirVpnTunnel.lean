import OrbCore.AirVpnObservation
import OrbCore.AirVpnSettings
import OrbCore.HarnessSessionRegistry

namespace OrbCore.AirVpnTunnel

open OrbBin.PosixExt OrbBin.Json Orb.AccountVpn OrbCore.Managed OrbCore.AirVpnSettings

abbrev Child := IO.Process.Child { stdin := .null, stdout := .null, stderr := .null }

structure Tunnel where
  child : Child
  port : UInt16
  addresses : List ExitAddress
  sessionEvidence : IO.Ref (Option (Nat × Array JVal))
  release : IO.Promise Unit
  owner : Task (Except IO.Error Unit)
  /-- Set once the child's exit has been observed. The system may then give
  its process id to another process, so the child is never polled, signalled
  or awaited again. -/
  reaped : IO.Ref Bool
  /-- The last exit this child was seen to use, with when and for which server and country.
  While the child lives, a check within `verifiedTtlMs` reuses it instead of probing again. -/
  verified : IO.Ref (Option (Nat × String × String × VerifiedTunnel))

/-- The first check that sees the exit also reaps the child, which frees its
process id. Every later check answers from the record. Callers hold the
allocation lock or own a tunnel that is not yet published. -/
def Tunnel.exited (t : Tunnel) : IO Bool := do
  if ← t.reaped.get then return true
  let gone ← try pure (← t.child.tryWait).isSome catch _ => pure true
  if gone then t.reaped.set true
  return gone

def Tunnel.stop (t : Tunnel) : IO Unit := do
  try
    unless ← t.exited do
      t.child.kill
      try discard t.child.wait finally t.reaped.set true
  finally
    t.release.resolve ()
    discard <| IO.wait t.owner

private def launch (profile : DeviceProfile) (port : UInt16) : IO (Except String Child) := do
  let cfg := profile.config ++ s!"\n[Socks5]\nBindAddress = 127.0.0.1:{port}\n"
  let mut cmd := "wireproxy"
  let mut argv := #["-c", "/dev/stdin"]
  if System.Platform.isLinux then
    -- Check the parent after arming the signal to cover death before setpriv runs.
    let pid ← IO.Process.getPID
    cmd := "setpriv"
    argv := #["--pdeathsig", "KILL", "--", "sh", "-c",
      "[ \"$PPID\" = \"$1\" ] || exit 1; shift; exec wireproxy \"$@\"", "orb-wireproxy", toString pid] ++ argv
  let args : IO.Process.SpawnArgs := {
    cmd, args := argv, stdin := .piped, stdout := .null, stderr := .null }
  let child ← try IO.Process.spawn args catch _ => return .error "vpn_process_unavailable"
  let (input, running) ← child.takeStdin
  try
    input.putStr cfg
    input.flush
  catch _ =>
    -- A child that already exited was reaped by the check itself.
    if (← running.tryWait).isNone then
      running.kill
      discard running.wait
    return .error "vpn_config_transfer_failed"
  return .ok running

/-- Linux delivers the parent-death signal when the spawning thread exits.
Keep that thread alive until the verified child is stopped and reaped. -/
private def start (profile : DeviceProfile) (port : UInt16) : IO (Except String Tunnel) := do
  if port == 0 then return .error "invalid_vpn_listener"
  let started ← IO.Promise.new
  let release ← IO.Promise.new
  let owner ← IO.asTask (prio := .dedicated) do
    let result ← try launch profile port catch _ => pure (.error "vpn_start_failed")
    started.resolve result
    if result.isOk then discard <| IO.wait release.result?
  let some result ← IO.wait started.result? | return .error "vpn_start_failed"
  let sessionEvidence ← IO.mkRef none
  let reaped ← IO.mkRef false
  let verified ← IO.mkRef none
  return result.map fun child => ⟨child, port, profile.addresses, sessionEvidence, release, owner, reaped, verified⟩

private def ownsSession (addresses : List ExitAddress) (session : JVal) : Bool :=
  ((session.fieldStr? "vpn_ip").bind AirVpnObservation.parseExit?).any addresses.contains

/-- How long a verified exit is trusted while its tunnel's child keeps running (Thomas, 10 Dec
2026: Connect and back-to-back turns re-probed the exit every time, 3–10 s each). A child that
exits is never trusted again (`exited`), and a failed probe clears the record. -/
def verifiedTtlMs : Nat := 30000

/-- The caller must hold the allocation lock while associating this observation
with a live generation and publishing the admitted binding. -/
def Tunnel.verify (t : Tunnel) (root server country : String) : IO (Option VerifiedTunnel) := do
  if ← t.exited then return none
  let now ← IO.monoMsNow
  if let some (checkedAt, s, c, ev) ← t.verified.get then
    if s == server && c == country && now >= checkedAt && now - checkedAt < verifiedTtlMs then
      return some ev
  -- Keep only this child's matching session rows. Every dispatch still probes
  -- the actual exit, and a replacement child starts with an empty cache.
  let recent := (← t.sessionEvidence.get).filter fun (checked, _) => now >= checked && now - checked < 10000
  let sessions ← match recent with
    | some (_, rows) => pure rows
    | none =>
      let .ok all ← activeSessions root | return none
      pure (all.filter (ownsSession t.addresses))
  let ipv6 := t.addresses.any fun | .v6 .. => true | _ => false
  let evidence ← AirVpnObservation.observe t.port ipv6 server country sessions
  if ← t.exited then return none
  if evidence.isSome && recent.isNone then t.sessionEvidence.set (some (now, sessions))
  t.verified.set (evidence.map fun ev => (now, server, country, ev))
  return evidence

def checkReservation (addresses : List ExitAddress) (sessions : Array JVal)
    (limit : Nat := defaultSessionLimit) : Except String Unit := do
  if (reserve limit sessions.size 0).isNone then throw "airvpn_session_limit"
  if addresses.isEmpty || sessions.any (fun s => ((s.fieldStr? "vpn_ip").bind AirVpnObservation.parseExit?).isNone) then
    throw "airvpn_session_evidence_unavailable"
  if sessions.any (ownsSession addresses) then throw "airvpn_device_in_use"

/-- The Core process that last started a tunnel on a device: which instance
(`prod` or `dev`) and which process. A tunnel dies with its Core process, but
AirVPN keeps listing its session for a few minutes. -/
structure Holder where
  service : String
  pid : UInt32
  startTicks : UInt64
  deriving DecidableEq, Repr

/-- Whether the session AirVPN still lists for a device is a leftover of this
instance's own tunnel, which a new handshake may replace. `recordedGone` says
the recorded process no longer exists. The record of this very process also
qualifies when its start time is known: it starts a device only when it runs
no tunnel on it. A missing record, another instance, or a process that may
still run keeps the device reserved for its holder. -/
def ownStaleSession (self : Holder) (recorded? : Option Holder) (recordedGone : Bool) : Bool :=
  match recorded? with
  | none => false
  | some h =>
    !self.service.isEmpty && h.service == self.service &&
      (recordedGone || (self.startTicks != 0 && h == self))

/-- Reservation for starting a device. A stale session of this instance is
replaced by the new handshake, so it neither blocks the start nor counts
against the session limit. -/
def checkStart (addresses : List ExitAddress) (sessions : Array JVal) (staleOwn : Bool)
    (limit : Nat := defaultSessionLimit) :
    Except String Unit :=
  checkReservation addresses (if staleOwn then sessions.filter (fun s => !ownsSession addresses s) else sessions) limit

private def holderPath? (sharedDir device : String) : Option System.FilePath :=
  if device.isEmpty || device.length > 128 || !device.all (fun c => c.isAlphanum || c == '-' || c == '_') then none
  else some ((System.FilePath.mk sharedDir) / s!"holder-{device}.json")

/-- The caller holds the coordinator lock. An unreadable record is no record. -/
def readHolder (sharedDir device : String) : IO (Option Holder) := do
  let some path := holderPath? sharedDir device | return none
  let raw ← try IO.FS.readFile path catch _ => return none
  let .ok value := OrbBin.Json.parse raw | return none
  let some service := value.fieldStr? "service" | return none
  let some pid := value.fieldNat? "pid" | return none
  let some ticks := value.fieldNat? "start_ticks" | return none
  return some ⟨service, pid.toUInt32, ticks.toUInt64⟩

/-- The caller holds the coordinator lock. The file is replaced, so an
instance running as another user can take the record over. A record that
cannot be written must not leave an older one naming someone else. -/
def recordHolder (sharedDir device : String) (holder : Holder) : IO Bool := do
  let some path := holderPath? sharedDir device | return false
  try IO.FS.removeFile path catch _ => pure ()
  try
    IO.FS.writeFile path (renderCompact (.obj #[
      ("service", .str holder.service),
      ("pid", .num (toString holder.pid)),
      ("start_ticks", .num (toString holder.startTicks))]))
    return true
  catch _ => return false

/-- This Core process as a holder. Without a readable start time (no Linux
`/proc`) the identity cannot be told from a later process with the same id. -/
def currentHolder : IO Holder := do
  let pid ← IO.Process.getPID
  let ticks ← OrbCore.HarnessSessionRegistry.readLiveProcStartTicks? pid
  return ⟨← currentManagedInstance, pid, ticks.getD 0⟩

/-- Only Linux ends a tunnel with its Core process (parent-death signal), and
only there the start time distinguishes a reused process id. A process that
cannot be observed counts as still running. -/
private def holderGone (h : Holder) : IO Bool := do
  if !System.Platform.isLinux || h.pid == 0 || h.startTicks == 0 then return false
  let obs ← OrbCore.HarnessSessionRegistry.observeProcStat h.pid
  return Orb.Kernel.procLivenessStep obs.procMissing obs.procReadError obs.isZombieOrDeadState 1
    obs.fieldsAfterComm h.startTicks obs.actualStartTicks == 0

/-- Dev and production use the same operator-owned directory. Hold the lock
through the handshake until AirVPN lists the session, so the next reservation
sees it. A device already in use cannot replace another consumer's session;
the leftover session of this instance's own stopped tunnel can be replaced. -/
def startVerified (root sharedDir device server country : String) (port : UInt16) :
    IO (Except String (Tunnel × VerifiedTunnel)) := do
  if sharedDir.isEmpty then return .error "vpn_coordinator_unconfigured"
  let lock ← flockExclusiveNb ((System.FilePath.mk sharedDir) / "airvpn.lock").toString
  if lock == 0xFFFFFFFE then return .error "vpn_coordinator_busy"
  if lock == 0xFFFFFFFF then return .error "vpn_coordinator_unavailable"
  try
    let some (endpoint, profile) ← readEndpoint root device | return .error "vpn_profile_unavailable"
    if endpoint.country != country || endpoint.server != server then return .error "vpn_profile_changed"
    let .ok sessions ← activeSessions root | return .error "airvpn_session_evidence_unavailable"
    let self ← currentHolder
    let recorded? ← readHolder sharedDir device
    let recordedGone ← match recorded? with
      | some h => holderGone h
      | none => pure false
    let limit ← sessionLimit root
    if let .error e := checkStart profile.addresses sessions (ownStaleSession self recorded? recordedGone) limit then
      return .error e
    let t ← match ← start profile port with
      | .ok t => pure t
      | .error e => return .error e
    let checked ← try
      let mut evidence := none
      for _ in [:6] do
        IO.sleep 1000
        if ← t.exited then break
        evidence ← t.verify root server country
        if evidence.isSome then break
      pure evidence
    catch _ => pure none
    if let some verified := checked then
      if ← recordHolder sharedDir device self then return .ok (t, verified)
      t.stop
      return .error "vpn_coordinator_unavailable"
    t.stop
    return .error "vpn_exit_unverified"
  finally closeFdRaw lock.toInt32

end OrbCore.AirVpnTunnel
