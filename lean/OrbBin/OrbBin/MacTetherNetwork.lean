import OrbBin.PosixExt
import OrbBin.Json
import Std.Sync.Mutex

namespace OrbBin.MacTetherNetwork
open OrbBin.PosixExt OrbBin.Json

/-- Kernel resources reserved for a worker lease; the source policy never edits main. -/
structure Link where
  requestId : String
  host : Nat
  deriving BEq

def Link.ip (l : Link) := s!"10.88.200.{l.host}"
def Link.iface (l : Link) := "owg" ++ ((l.requestId.replace "-" "").take 12).toString
def Link.alias (l : Link) := s!"orb-mac-tether:{l.requestId}"
def Link.table (l : Link) : String := Id.run do
  let hash := LeanSys.Auth.sha256Bytes l.requestId.toUTF8
  let mut table := 0x10000000
  for i in [0:3] do table := table + (hash.get! i).toNat * 256 ^ i
  return toString table
def Link.rule (l : Link) := #["priority", "18200", "from", s!"{l.ip}/32", "to", "10.88.200.1/32", "lookup", l.table]

def link? (requestId ip : String) : Option Link := do
  let id ← parseUuidCanonical? requestId
  let word ← parseIpv4U32? ip
  let host := (word &&& 255).toNat
  let l := Link.mk id host
  if host < 10 || host > 250 || l.ip != ip then none else some l

private def net (cmd : String) (args : Array String) : IO IO.Process.Output :=
  IO.Process.output { cmd, args, env := #[("PATH", some "/run/current-system/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"), ("LANG", some "C")] }

private def checked (cmd : String) (args : Array String) : IO Unit := do
  let out ← net cmd args
  unless out.exitCode == 0 do
    -- wg diagnostics can contain key material. Keep the failure stage only.
    throw <| IO.userError s!"{cmd} {args[0]?.getD ""} failed (exit {out.exitCode})"

private def root : IO System.FilePath := do
  return ⟨(← getEnvNonEmpty "ORB_MAC_TETHER_RUN_DIR").getD "/run/orb-mac-tether"⟩

private def dry : IO Bool := do return (← getEnvNonEmpty "ORB_PRIVD_MAC_TETHER_DRY_RUN") == some "1"

private def record (dir : System.FilePath) : IO (Option JVal) := do
  let file := dir / "network-v2.json"
  unless (← statPath file.toString).exists_ do return none
  let .ok j := Json.parse (← IO.FS.readFile file) | throw (IO.userError "Unreadable tether journal")
  return some j

private def writeRecord (dir : System.FilePath) (j : JVal) : IO Unit := do
  if let .error e ← writeAtomicPrivate0600 (dir / "network-v2.json") (renderCompact j).toUTF8 then
    throw (IO.userError e)

private def ownedLink? (l : Link) : IO (Option Bool) := do
  let out ← net "ip" #["-N", "-j", "-d", "link", "show", "dev", l.iface]
  if out.exitCode != 0 then
    if out.stderr.contains "does not exist" then return none
    throw (IO.userError "Cannot inspect tether link")
  let .ok (.arr rows) := Json.parse out.stdout | throw (IO.userError "Invalid link metadata")
  let some row := rows[0]? | return none
  let alias := (row.fieldStr? "ifalias").getD ""
  -- IFLA_GROUP is atomic with RTM_NEWLINK. The UUID alias is set afterwards;
  -- a crash between the two still leaves a journaled, attributable device.
  return some ((row.fieldOrNull "linkinfo").fieldStr? "info_kind" == some "wireguard" &&
    row.fieldStr? "group" == some l.table && (alias.isEmpty || alias == l.alias))

initialize networkLock : Std.Mutex Unit ← Std.Mutex.new ()

private def removeFileIfPresent (file : System.FilePath) : IO Unit := do
  if (← statPath file.toString).exists_ then IO.FS.removeFile file

/-- Called only under networkLock, with the root-owned journal for this UUID.
    Alias comparison fences a stale callback after the slot has changed owners. -/
private def release (dir : System.FilePath) (l : Link) : IO Unit := do
  unless ← dry do
    if (← ownedLink? l) == some true then
      let rules ← net "ip" (#["-4", "rule", "show"] ++ l.rule)
      unless rules.exitCode == 0 do throw (IO.userError "Could not inspect tether route rule")
      unless rules.stdout.trimAscii.isEmpty do checked "ip" (#["-4", "rule", "del"] ++ l.rule)
      checked "ip" #["link", "del", "dev", l.iface]
  for name in ["wg.key", "peer.psk", "network-v2.json"] do removeFileIfPresent (dir / name)
  try IO.FS.removeDir dir catch _ => pure ()

private def routeReady (l : Link) : IO Bool := do
  if ← dry then return true
  if (← ownedLink? l) != some true then return false
  let r ← net "ip" #["-o", "-4", "route", "get", "10.88.200.1", "from", l.ip]
  return r.exitCode == 0 && (" " ++ r.stdout ++ " ").contains (" dev " ++ l.iface ++ " ")

def activate (l : Link) (uid expiry : Nat) (proof secret psk peer endpoint : String) : IO Unit :=
  networkLock.atomically do
    if expiry ≤ (← nowEpoch).toNat then throw (IO.userError "Lease expired during activation")
    let base ← root
    let dir := base / l.requestId
    if let .error e ← ensurePrivateDir0700 base then throw (IO.userError e)
    if let .error e ← ensurePrivateDir0700 dir then throw (IO.userError e)
    if let some j ← record dir then
      unless j.fieldNat? "uid" == some uid && j.fieldStr? "proof" == some proof &&
          j.fieldStr? "ip" == some l.ip do throw (IO.userError "Lease binding mismatch")
      if j.fieldBool? "ready" == some true && (← routeReady l) then return
      release dir l
      if let .error e ← ensurePrivateDir0700 dir then throw (IO.userError e)
    -- Reserve only empty slots. In particular do not change a legacy global
    -- interface that still carries the same local /32.
    unless ← dry do
      let addr ← net "ip" #["-o", "-4", "address", "show", "to", s!"{l.ip}/32"]
      let rules ← net "ip" #["-4", "rule", "show", "table", l.table]
      let routes ← net "ip" #["-4", "route", "show", "table", l.table]
      let tableEmpty := (routes.exitCode == 0 && routes.stdout.trimAscii.isEmpty) ||
        routes.stderr.contains "FIB table does not exist"
      if !tableEmpty || (← ownedLink? l).isSome || addr.exitCode != 0 || !addr.stdout.trimAscii.isEmpty ||
          rules.exitCode != 0 || !rules.stdout.trimAscii.isEmpty then
        throw (IO.userError "Lease network slot already in use")
    let j := JVal.obj #[("uid", .nat uid), ("expires_at", .nat expiry), ("proof", .str proof),
      ("ip", .str l.ip), ("ready", .bool false)]
    writeRecord dir j
    try
      unless ← dry do
        checked "ip" #["link", "add", "dev", l.iface, "group", l.table, "type", "wireguard"]
        checked "ip" #["link", "set", "dev", l.iface, "alias", l.alias]
        checked "ip" #["address", "add", s!"{l.ip}/32", "dev", l.iface]
        for (name, value) in [("wg.key", secret), ("peer.psk", psk)] do
          if let .error e ← writeAtomicPrivate0600 (dir / name) (value ++ "\n").toUTF8 then throw (IO.userError e)
        let args := #["set", l.iface, "private-key", (dir / "wg.key").toString, "peer", peer,
          "preshared-key", (dir / "peer.psk").toString, "allowed-ips", "10.88.200.1/32",
          "persistent-keepalive", "25"]
        checked "wg" (if endpoint.isEmpty then args else args ++ #["endpoint", endpoint])
        removeFileIfPresent (dir / "wg.key")
        removeFileIfPresent (dir / "peer.psk")
        checked "ip" #["link", "set", "dev", l.iface, "mtu", "1420", "up"]
        checked "ip" #["-4", "route", "add", "10.88.200.1/32", "dev", l.iface, "src", l.ip, "table", l.table]
        checked "ip" (#["-4", "rule", "add"] ++ l.rule)
        unless ← routeReady l do throw (IO.userError "Source route verification failed")
      writeRecord dir (j.setField "ready" (.bool true))
    catch e =>
      release dir l
      throw e

def deactivate (id : String) (uid : Nat) (proof : String) : IO Unit :=
  networkLock.atomically do
    let dir := (← root) / id
    let some j ← record dir | return
    unless j.fieldNat? "uid" == some uid && j.fieldStr? "proof" == some proof do
      throw (IO.userError "Lease release credential mismatch")
    let some l := (j.fieldStr? "ip").bind (link? id) | throw (IO.userError "Invalid tether journal")
    release dir l

/-- Sweep persisted activations, including those recovered after a broker restart. -/
def reap : IO Unit := do
  let base ← root
  unless (← statPath base.toString).isDir do return
  for entry in ← base.readDir do
    if let some id := parseUuidCanonical? entry.fileName then
      try
        networkLock.atomically do
          if let some j ← record entry.path then
            if (j.fieldNat? "expires_at").getD 0 ≤ (← nowEpoch).toNat ||
                j.fieldBool? "ready" != some true then
              if let some l := (j.fieldStr? "ip").bind (link? id) then release entry.path l
      catch _ => pure ()

end OrbBin.MacTetherNetwork
