import OrbCore.AccountVpnPool
import LeanSys.Auth

namespace OrbCore.AccountVpnRelay

open LeanSys.Posix LeanSys.Auth OrbNetLeaf.TlsHttp

/-- The username names the exact credential and provider. The password is a
domain-separated MAC that remains usable when Core restarts on its fixed port. -/
def password (operatorKey user : String) : String :=
  hmacSha256Hex operatorKey ("orb-airvpn-socks-v1\x00" ++ user)

def proxyUrl (operatorKey : String) (port : UInt16) (provider account : String)
    (host : String := "127.0.0.1") (scheme : String := "socks5") : Option String := do
  let user := provider ++ "/" ++ account
  let effHost := host.trimAscii.toString
  guard (!operatorKey.isEmpty && port != 0 && !provider.isEmpty && !provider.contains '/' &&
    !account.isEmpty && !effHost.isEmpty && user.utf8ByteSize ≤ 255)
  return s!"{scheme}://{OrbBin.HttpClient.urlEncodeComponent user}:{password operatorKey user}@{effHost}:{port}"

/-- The same relay URL for clients that speak only HTTP `CONNECT` (Node's and Bun's `fetch`:
    Pi and OpenCode), with the same credential. -/
def httpProxyUrl (url : String) : String :=
  if url.startsWith "socks5h://" then "http://" ++ (url.drop 10).toString
  else if url.startsWith "socks5://" then "http://" ++ (url.drop 9).toString
  else url

private def hexNibble? (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
  else none

/-- `%XX`-decoding of a proxy URL's user, as clients may send it undecoded. -/
private def percentDecoded (s : String) : String := Id.run do
  let cs := s.toList.toArray
  let mut out := ByteArray.empty
  let mut i := 0
  while i < cs.size do
    if cs[i]! == '%' && i + 2 < cs.size then
      match hexNibble? cs[i + 1]!, hexNibble? cs[i + 2]! with
      | some hi, some lo =>
        out := out.push (hi * 16 + lo).toUInt8
        i := i + 3
      | _, _ =>
        out := out ++ cs[i]!.toString.toUTF8
        i := i + 1
    else
      out := out ++ cs[i]!.toString.toUTF8
      i := i + 1
  return (String.fromUTF8? out).getD s

/-- Valid DNS name or IPv4/IPv6 literal accepted by `AccountVpnRelay` before forwarding to
    `wireproxy`'s SOCKS5 listener (`ATYP = 0x03`, `0x01`, or `0x04`). -/
private def isValidRelayHost (host : String) : Bool :=
  !host.isEmpty && host.length ≤ 253 &&
  (host.all (fun c => c.isAlphanum || c == '.' || c == '-' || c == '_') ||
   (host.contains ':' && host.all (fun c => ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f') || ('A' ≤ c && c ≤ 'F') || c == ':' || c == '.')))

/-- An HTTP `CONNECT host:port` head with `Proxy-Authorization: Basic …`: the destination and the
    user and MAC it carries (the SOCKS greeting's credential). -/
def parseConnect? (head : String) : Option (String × UInt16 × String × String) := do
  let lines := (head.splitOn "\r\n").filter (!·.isEmpty)
  let first ← lines.head?
  let parts := first.splitOn " "
  guard (parts.length == 3 && parts.head? == some "CONNECT")
  let target ← parts[1]?
  let (host, portStr) ←
    if target.startsWith "[" then
      match target.splitOn "]:" with
      | [h, p] => some ((h.drop 1).toString, p)
      | _ => none
    else
      match target.splitOn ":" with
      | [h, p] => some (h, p)
      | _ => none
  let port ← portStr.toNat?
  guard (isValidRelayHost host && 0 < port && port < 65536)
  let auth ← lines.findSome? fun l =>
    if l.toLower.startsWith "proxy-authorization:" then some (l.drop 20).toString.trimAscii.toString else none
  guard ((auth.take 6).toString.toLower == "basic ")
  let raw ← OrbBin.PosixExt.base64Decode? (auth.drop 6).toString.trimAscii.toString
  let cred ← String.fromUTF8? raw
  let segs := cred.splitOn ":"
  guard (segs.length ≥ 2)
  let mac ← segs.getLast?
  return (host, port.toUInt16, percentDecoded (String.intercalate ":" segs.dropLast), mac)

/-- The account a relay credential names, when its MAC is valid. -/
private def verify? (key user mac : String) : Option (String × String) := do
  guard (!key.isEmpty && ctEqString (password key user) mac)
  let provider := (user.takeWhile (· != '/')).toString
  let account := (user.drop (provider.length + 1)).toString
  guard (!provider.isEmpty && !account.isEmpty)
  return (provider, account)

/-- SOCKS5 greeting and user/password sub-negotiation, the version byte already read. -/
private def auth? (fd : Fd) (key : String) (deadline : Nat) : IO (Option (String × String)) := do
  let some count ← readSocksBytes fd 1 deadline | return none
  let some methods ← readSocksBytes fd count[0]!.toNat deadline | return none
  if !methods.data.contains 2 then
    discard <| writeAll fd ⟨#[5, 255]⟩
    return none
  unless (← writeAll fd ⟨#[5, 2]⟩).isOk do return none
  let some head ← readSocksBytes fd 2 deadline | return none
  if head[0]! != 1 || head[1]! == 0 then return none
  let some name ← readSocksBytes fd head[1]!.toNat deadline | return none
  let some size ← readSocksBytes fd 1 deadline | return none
  let some signature ← readSocksBytes fd size[0]!.toNat deadline | return none
  let some user := String.fromUTF8? name | return none
  let some mac := String.fromUTF8? signature | return none
  let some named := verify? key user mac
    | discard <| writeAll fd ⟨#[1, 1]⟩; return none
  unless (← writeAll fd ⟨#[1, 0]⟩).isOk do return none
  return some named

private def formatIpv6Word (hi lo : UInt8) : String :=
  let w := (hi.toNat <<< 8) ||| lo.toNat
  String.ofList (Nat.toDigits 16 w)

private def destination? (fd : Fd) (deadline : Nat) : IO (Option (String × UInt16)) := do
  let some head ← readSocksBytes fd 4 deadline | return none
  unless head[0]! == 5 && head[1]! == 1 && head[2]! == 0 do return none
  let host ← match head[3]! with
    | 3 => do
      let some length ← readSocksBytes fd 1 deadline | return none
      if length[0]! == 0 then return none
      let some name ← readSocksBytes fd length[0]!.toNat deadline | return none
      let some h := String.fromUTF8? name | return none
      if !isValidRelayHost h then return none
      pure h
    | 1 => do
      let some ipv4 ← readSocksBytes fd 4 deadline | return none
      pure s!"{ipv4[0]!}.{ipv4[1]!}.{ipv4[2]!}.{ipv4[3]!}"
    | 4 => do
      let some ipv6 ← readSocksBytes fd 16 deadline | return none
      let parts := (List.range 8).map fun i => formatIpv6Word ipv6[2 * i]! ipv6[2 * i + 1]!
      pure (String.intercalate ":" parts)
    | _ => return none
  let some bytes ← readSocksBytes fd 2 deadline | return none
  let port := (bytes[0]!.toUInt16 <<< 8) ||| bytes[1]!.toUInt16
  if port == 0 then return none
  return some (host, port)

private def reply (fd : Fd) (code : UInt8) : IO Bool := do
  return (← writeAll fd ⟨#[5, code, 0, 1, 0, 0, 0, 0, 0, 0]⟩).isOk

private def pump (client upstream : Fd) (stopping : IO Bool) : IO Unit := do
  let fds := #[client, upstream]
  let mut lastByte ← IO.monoMsNow
  repeat
    if ← stopping then return
    if (← IO.monoMsNow) - lastByte ≥ 300000 then return
    let .ok ready ← pollFdSet fds 1000 | return
    if !ready.isEmpty then lastByte ← IO.monoMsNow
    for idx in ready do
      let chunk ← readStreamChunk fds[idx]! 16384
      if chunk.isEmpty || (← stopping) then return
      unless (← writeAll fds[1 - idx]! chunk).isOk do return

/-- An HTTP request head, its first byte already read: up to the blank line, at most 8 KiB. -/
private def readHead (fd : Fd) (first : UInt8) (deadline : Nat) : IO (Option String) := do
  let mut buf : ByteArray := ByteArray.empty.push first
  while buf.size < 8192 do
    let some b ← readSocksBytes fd 1 deadline | return none
    buf := buf.push b[0]!
    let n := buf.size
    if n ≥ 4 && buf[n - 4]! == 13 && buf[n - 3]! == 10 && buf[n - 2]! == 13 && buf[n - 1]! == 10 then
      return String.fromUTF8? buf
  return none

/-- One client: SOCKS5 (`agy`, `curl`, Go) or HTTP `CONNECT` (Node and Bun `fetch`: Pi and
    OpenCode), with the same credential and the same tunnel. The relay has only one outbound entry
    point, this verified loopback listener; network destinations are resolved by the WireGuard
    transport. -/
def serve (fd : Fd) (key : String)
    (resolve : String → String → IO (Except String AccountVpnPool.Gateway)) (stopping : IO Bool := pure false) : IO Unit := do
  let deadline := (← IO.monoMsNow) + 10000
  let some first ← readSocksBytes fd 1 deadline | return
  let http := first[0]! == 67
  let answer := fun (code : UInt8) => do
    if http then
      let line := if code == 0 then "HTTP/1.1 200 Connection Established" else if code == 2 then "HTTP/1.1 403 Forbidden" else "HTTP/1.1 502 Bad Gateway"
      return (← writeAll fd (line ++ "\r\n\r\n").toUTF8).isOk
    else reply fd code
  let some (provider, account, host, port) ← (if http then do
      let some head ← readHead fd first[0]! deadline | return none
      let some (host, port, user, mac) := parseConnect? head
        | discard <| writeAll fd "HTTP/1.1 400 Bad Request\r\n\r\n".toUTF8; return none
      let some (provider, account) := verify? key user mac
        | discard <| writeAll fd "HTTP/1.1 407 Proxy Authentication Required\r\n\r\n".toUTF8; return none
      return some (provider, account, host, port)
    else do
      if first[0]! != 5 then return none
      let some (provider, account) ← auth? fd key deadline | return none
      let some (host, port) ← destination? fd deadline | discard <| reply fd 8; return none
      return some (provider, account, host, port)) | return
  let .ok gateway ← resolve provider account | discard <| answer 2; return
  if gateway.port == 0 || (← gateway.revoked.get) then discard <| answer 2; return
  let .ok upstream ← tcpConnectTimed "127.0.0.1" gateway.port 5000 | discard <| answer 5; return
  try
    unless ← negotiateSocks upstream host port ((← IO.monoMsNow) + 15000) do
      discard <| answer 5
      return
    if ← answer 0 then pump fd upstream (do return (← gateway.revoked.get) || (← stopping))
  finally discard <| closeFd upstream

structure Listener where
  port : UInt16
  stopping : IO.Ref Bool
  work : Task (Except IO.Error Unit)

def start (port : UInt16) (key : String) (resolve : String → String → IO (Except String AccountVpnPool.Gateway))
    (bindHost : String := "127.0.0.1") :
    IO (Except String Listener) := do
  if key.isEmpty then return .error "vpn_relay_key_unavailable"
  let effBind := let b := bindHost.trimAscii.toString; if b.isEmpty then "127.0.0.1" else b
  let .ok (fd, bound) ← tcpListen effBind port 64 | return .error "vpn_relay_bind_failed"
  let stopping ← IO.mkRef false
  let work ← IO.asTask (prio := .dedicated) do
    let workers ← IO.mkRef (#[] : Array (Task (Except IO.Error Unit)))
    try
      while !(← stopping.get) do
        let .ok client ← tcpAcceptPoll fd 250 | continue
        let live ← (← workers.get).filterM (fun task => return !(← IO.hasFinished task))
        if live.size ≥ 64 then
          discard <| closeFd client
        else
          let worker ← IO.asTask (prio := .dedicated) do
            try serve client key resolve stopping.get finally discard <| closeFd client
          workers.set (live.push worker)
    finally
      discard <| closeFd fd
      for worker in ← workers.get do discard <| IO.wait worker
  return .ok ⟨bound, stopping, work⟩

/-- The configured port must survive Core restarts because the credential owner
stores the relay URL. Only a current VPN preference can open its tunnel. -/
def configured (rawPort? : Option String) (operatorKey dir : String) (secure : Bool)
    (pool : AccountVpnPool.Pool) (store : OrbCore.Store.CoreStore)
    (bindHost : String := "127.0.0.1") :
    IO (Except String (Option Listener)) := do
  let some raw := rawPort? | return .ok none
  let some n := raw.toNat? | return .error "invalid_airvpn_relay_port"
  if n == 0 || n > 65535 || !secure || operatorKey.isEmpty || dir.isEmpty then
    return .error "invalid_airvpn_relay_configuration"
  let listener ← start n.toUInt16 operatorKey (fun provider account => do
    let .ok (some pref) ← AccountVpnRoutes.read store.missionsDb account | return .error "vpn_route_unavailable"
    AccountVpnPool.allocateGateway pool store.rootDir dir store.missionsDb account provider pref) bindHost
  return listener.map some

def Listener.stop (listener : Listener) : IO Unit := do
  listener.stopping.set true
  discard <| IO.wait listener.work

end OrbCore.AccountVpnRelay
