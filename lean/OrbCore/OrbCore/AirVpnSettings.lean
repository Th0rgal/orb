import OrbCore.AirVpnObservation
import OrbBin.HttpClient
import OrbCore.Managed

namespace OrbCore.AirVpnSettings

open OrbBin.Json OrbBin.PosixExt OrbCore.Managed

structure DeviceProfile where
  config : String
  addresses : List Orb.AccountVpn.ExitAddress

/-- Accept the single-interface, single-peer data fields used by AirVPN's
WireGuard exporter. Never import shell directives from wg-quick profiles. -/
def parseProfile (raw : String) : Except String DeviceProfile := do
  if raw.utf8ByteSize > 30000 then throw "invalid_wireguard_profile"
  let mut stanza := ""
  let mut config := ""
  let mut addresses := []
  let mut seen : List (String × String) := []
  for rawLine in raw.splitOn "\n" do
    let line := rawLine.trimAscii.toString
    if line.isEmpty || line.startsWith "#" then continue
    if line == "[Interface]" && stanza.isEmpty then
      config := config ++ "[Interface]\n"
      stanza := "interface"
      continue
    if line == "[Peer]" && stanza == "interface" then
      config := config ++ "[Peer]\n"
      stanza := "peer"
      continue
    let name := (line.takeWhile (· != '=')).toString
    unless line.contains '=' do throw "invalid_wireguard_profile"
    let value := (line.drop (name.length + 1)).trimAscii.toString
    let field := name.trimAscii.toString
    let permitted := if stanza == "interface" then
        ["PrivateKey", "Address", "DNS", "MTU"]
      else if stanza == "peer" then
        ["PublicKey", "PresharedKey", "Endpoint", "AllowedIPs", "PersistentKeepalive"]
      else []
    unless permitted.contains field && !(seen.contains (stanza, field)) &&
        !value.isEmpty && value.toList.all (fun (c : Char) => c.isAlphanum || "+/=.,:-[] ".contains c) do
      throw "invalid_wireguard_profile"
    if field == "Address" then
      for part in value.splitOn "," do
        let pieces := part.trimAscii.toString.splitOn "/"
        let addr :: suffix := pieces | throw "invalid_wireguard_address"
        let some ip := AirVpnObservation.parseExit? addr | throw "invalid_wireguard_address"
        match suffix with
        | [] => pure ()
        | [mask] =>
          let some prefixLen := mask.toNat? | throw "invalid_wireguard_address"
          let maxBits := match ip with | .v4 _ => 32 | .v6 .. => 128
          unless prefixLen ≤ maxBits do throw "invalid_wireguard_address"
        | _ => throw "invalid_wireguard_address"
        addresses := ip :: addresses
    if field == "DNS" then
      unless (value.splitOn ",").all (fun literal =>
        let ip := literal.trimAscii.toString
        (Std.Net.IPv4Addr.ofString ip).isSome || (Std.Net.IPv6Addr.ofString ip).isSome) do
        throw "invalid_wireguard_dns"
    if ["PrivateKey", "PublicKey", "PresharedKey"].contains field then
      unless (base64Decode? value).any (·.size == 32) do throw "invalid_wireguard_key"
    config := config ++ field ++ " = " ++ value ++ "\n"
    seen := (stanza, field) :: seen
  for pair in [("interface", "DNS"), ("interface", "PrivateKey"), ("interface", "Address"),
      ("peer", "PublicKey"), ("peer", "Endpoint"), ("peer", "AllowedIPs")] do
    unless seen.contains pair do throw "incomplete_wireguard_profile"
  return ⟨config, addresses⟩

/-- Missing session evidence cannot be interpreted as a free slot. -/
def sessionRecords? (response : JVal) : Option (Array JVal) := do
  guard (response.fieldStr? "result" == some "ok")
  response.fieldArr? "sessions"

/-- Only the runtime owner receives session records; the settings endpoint returns the count. -/
def activeSessions (root : String) : IO (Except (Nat × String) (Array JVal)) := do
  let .ok key ← openAirVpnSecret root .apiKey
    | return .error (409, "airvpn_api_key_unavailable")
  let payload := JVal.obj #[("key", .str key), ("format", .str "json")]
  let .ok (200, _, some response) ← OrbBin.HttpClient.sendJsonRequest "POST"
      "https://airvpn.org/api/userinfo/" none (some payload) #[] 10000 262144
    | return .error (502, "airvpn_session_lookup_failed")
  let some sessions := sessionRecords? response
    | return .error (502, "airvpn_session_evidence_unavailable")
  return .ok sessions

structure Endpoint where
  device : String
  country : String
  server : String
  deriving DecidableEq, Repr

def deviceNames (root : String) : IO (Array String) := do
  let dir := managedSecretDir root
  let mut names := #[]
  if ← dir.pathExists then
    for entry in ← dir.readDir do
      if entry.fileName.startsWith "airvpn-device-" && entry.fileName.endsWith ".aead" then
        names := names.push ((entry.fileName.drop 14).dropEnd 5).toString
  return names.qsort (· < ·)

def readEndpoint (root device : String) : IO (Option (Endpoint × DeviceProfile)) := do
  let .ok raw ← openAirVpnSecret root (.device device) | return none
  let .ok j := parse raw | return none
  return do
    let country ← j.fieldStr? "country"
    let server ← j.fieldStr? "server"
    let profile ← j.fieldStr? "profile"
    let parsed ← (parseProfile profile).toOption
    return (⟨device, country, server⟩, parsed)

def endpoints (root : String) : IO (List Endpoint) := do
  let mut all := []
  for device in ← deviceNames root do
    if let some (endpoint, _) ← readEndpoint root device then all := endpoint :: all
  return all.reverse

def profileSummaries (root : String) : IO (Array JVal) := do
  let mut items := #[]
  for id in ← deviceNames root do
    match ← readEndpoint root id with
    | some (ep, _) =>
      items := items.push (.obj #[("device", .str id), ("country", .str ep.country), ("server", .str ep.server)])
    | none =>
      items := items.push (.obj #[("device", .str id)])
  return items

abbrev SaveSecret := String → AirVpnSecret → String → IO (Except String Unit)
abbrev DeleteSecret := String → AirVpnSecret → IO (Except String Unit)

def defaultSessionLimit : Nat := 5

def parseSessionLimit? (raw : String) : Option Nat :=
  match raw.trimAscii.toString.toNat? with
  | some n => if 1 ≤ n && n ≤ 100 then some n else none
  | none => none

private def sessionLimitPath (root : String) : System.FilePath :=
  (System.FilePath.mk root) / "airvpn-session-limit"

/-- Configured AirVPN concurrent session limit (defaults to 5; supports extra purchased slots). -/
def sessionLimit (root : String) : IO Nat := do
  if let some env := ← IO.getEnv "ORB_AIRVPN_SESSION_LIMIT" then
    if let some n := parseSessionLimit? env then return n
  let path := sessionLimitPath root
  if ← path.pathExists then
    let raw ← try IO.FS.readFile path catch _ => pure ""
    if let some n := parseSessionLimit? raw then return n
  return defaultSessionLimit

def saveSessionLimit (root : String) (limit : Nat) : IO (Except String Unit) := do
  if !(1 ≤ limit && limit ≤ 100) then return .error "invalid_airvpn_session_limit"
  try
    IO.FS.createDirAll (System.FilePath.mk root)
    IO.FS.writeFile (sessionLimitPath root) s!"{limit}\n"
    return .ok ()
  catch _ => return .error "session_limit_write_failed"

def settings (root method : String) (payload : ByteArray)
    (save : SaveSecret := sealAirVpnSecret)
    (delete : DeleteSecret := deleteAirVpnSecret)
    (tunnels : Array JVal := #[]) : IO (Nat × JVal) := do
  let err := fun (status : Nat) (code : String) => (status, JVal.obj #[("error", .str code)])
  if method == "GET" then
    let devices ← deviceNames root
    let profiles ← profileSummaries root
    let limit ← sessionLimit root
    return (200, .obj #[
      ("api_key_configured", .bool (← airVpnSecretConfigured root .apiKey)),
      ("session_limit", .num (toString limit)),
      ("devices", .arr (devices.map JVal.str)),
      ("profiles", .arr profiles),
      ("active_tunnels", .arr tunnels)
    ])
  if method == "POST" then
    let limit ← sessionLimit root
    match ← activeSessions root with
    | .ok sessions =>
      return (200, .obj #[("active_sessions", .num (toString sessions.size)), ("session_limit", .num (toString limit))])
    | .error (status, code) => return err status code
  if method == "DELETE" then
    if payload.size > 1024 then return err 413 "settings_too_large"
    let .ok j := parseBytes payload | return err 400 "invalid_json"
    let some id := j.fieldStr? "device_id" | return err 400 "expected_device_id"
    match ← delete root (.device id) with
    | .ok () => return (200, .obj #[("deleted", .bool true)])
    | .error "invalid_airvpn_device" => return err 400 "invalid_airvpn_device"
    | .error "managed_secret_seal_busy" => return err 409 "secret_store_busy"
    | .error _ => return err 503 "secret_store_unavailable"
  if method != "PUT" then return err 405 "method_not_allowed"
  if payload.size > 32768 then return err 413 "settings_too_large"
  let .ok j := parseBytes payload | return err 400 "invalid_json"
  if let some rawLimit := j.field? "session_limit" then
    if (j.fieldStr? "api_key").isNone && (j.fieldStr? "device_id").isNone && (j.fieldStr? "profile").isNone then
      let some limit := rawLimit.asNat? | return err 400 "invalid_airvpn_session_limit"
      match ← saveSessionLimit root limit with
      | .ok () => return (200, .obj #[("saved", .bool true), ("session_limit", .num (toString limit))])
      | .error "invalid_airvpn_session_limit" => return err 400 "invalid_airvpn_session_limit"
      | .error _ => return err 503 "secret_store_unavailable"
  let (secret, value) ← match j.fieldStr? "api_key", j.fieldStr? "device_id", j.fieldStr? "profile" with
    | some key, none, none => do
      let clean := key.trimAscii.toString
      if clean.isEmpty || clean.length > 512 || clean.any Char.isWhitespace then
        return err 400 "invalid_airvpn_api_key"
      pure (AirVpnSecret.apiKey, clean)
    | none, some id, some profile => do
      if let .error e := parseProfile profile then return err 400 e
      match j.field? "country", j.field? "server" with
      | none, none => pure (AirVpnSecret.device id, profile)
      | some (.str country), some (.str server) =>
        unless country.length == 2 && country.toList.all (fun c => 'A' ≤ c && c ≤ 'Z') &&
            !server.isEmpty && server.length ≤ 64 && server.all (fun c => c.isAlphanum || c == '-') do
          return err 400 "invalid_airvpn_server"
        pure (AirVpnSecret.device id, renderCompact (.obj #[("country", .str country),
          ("server", .str server), ("profile", .str profile)]))
      | _, _ => return err 400 "expected_country_and_server"
    | _, _, _ => return err 400 "expected_api_key_or_device_profile"
  match ← save root secret value with
  | .ok () => return (200, .obj #[("saved", .bool true)])
  | .error "invalid_airvpn_device" => return err 400 "invalid_airvpn_device"
  | .error "managed_secret_seal_busy" => return err 409 "secret_store_busy"
  | .error _ => return err 503 "secret_store_unavailable"

end OrbCore.AirVpnSettings
