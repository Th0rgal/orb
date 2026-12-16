import OrbCore.AccountVpnRelay

namespace OrbCore.AccountVpnRelayTests

open LeanSys.Posix OrbNetLeaf.TlsHttp OrbCore.AccountVpnRelay

private def expect (fd : Fd) (bytes : ByteArray) : IO Unit := do
  let some read ← readSocksBytes fd bytes.size ((← IO.monoMsNow) + 4000) | throw (IO.userError "relay timeout")
  unless read == bytes do throw (IO.userError "unexpected relay bytes")

private def write (fd : Fd) (bytes : ByteArray) : IO Unit := do
  unless (← writeAll fd bytes).isOk do throw (IO.userError "relay write failed")

private def login (fd : Fd) (user mac : String) : IO Unit := do
  write fd ⟨#[5, 1, 2]⟩
  expect fd ⟨#[5, 2]⟩
  write fd (⟨#[1, user.utf8ByteSize.toUInt8]⟩ ++ user.toUTF8 ++ ⟨#[mac.utf8ByteSize.toUInt8]⟩ ++ mac.toUTF8)

def run : IO Unit := do
  let .ok (gateway, port) ← tcpListen "127.0.0.1" 0 4 | throw (IO.userError "gateway listen")
  let key := "test-key"
  let user := "openai/acct"
  let mac := password key user
  let calls ← IO.mkRef 0
  let revoked ← IO.mkRef false
  let listener ← IO.ofExcept (← start 0 key fun provider account => do
    calls.modify (· + 1)
    if provider == "openai" && account == "acct" then return .ok ⟨port, revoked⟩
    return .error "no_binding")
  let request := ⟨#[5, 1, 0, 3, 4]⟩ ++ "test".toUTF8 ++ ⟨#[1, 187]⟩
  let accepted : ByteArray := ⟨#[5, 0, 0, 1, 0, 0, 0, 0, 0, 0]⟩
  let connect := do
    let .ok fd ← tcpConnectTimed "127.0.0.1" listener.port 1000 | throw (IO.userError "connect relay")
    pure fd
  try
    let bad ← connect
    try
      login bad "openai/other" mac
      expect bad ⟨#[1, 1]⟩
      unless (← calls.get) == 0 do throw (IO.userError "invalid credential reached allocator")
    finally discard <| closeFd bad
    let blocked ← connect
    try
      login blocked "openai/other" (password key "openai/other")
      expect blocked ⟨#[1, 0]⟩
      write blocked request
      expect blocked ⟨#[5, 2, 0, 1, 0, 0, 0, 0, 0, 0]⟩
    finally discard <| closeFd blocked
    let peer ← IO.asTask (prio := .dedicated) do
      let .ok fd ← tcpAcceptPoll gateway 5000 | throw (IO.userError "inner connection missing")
      try
        expect fd ⟨#[5, 1, 0]⟩
        write fd ⟨#[5, 0]⟩
        expect fd request
        write fd accepted
        expect fd "client".toUTF8
        write fd "server".toUTF8
        let trailing ← readSocksBytes fd 1 ((← IO.monoMsNow) + 4000)
        if trailing.isSome then throw (IO.userError "revoked relay forwarded bytes")
      finally discard <| closeFd fd
    let good ← connect
    try
      login good user mac
      expect good ⟨#[1, 0]⟩
      write good request
      expect good accepted
      write good "client".toUTF8
      expect good "server".toUTF8
      revoked.set true
      discard <| writeAll good "after".toUTF8
      let .ok ready ← pollFdSet #[good] 3000 | throw (IO.userError "relay poll failed")
      unless !ready.isEmpty && (← readStreamChunk good 1).isEmpty do
        throw (IO.userError "revoked relay connection stayed open")
    finally discard <| closeFd good
    IO.ofExcept (← IO.wait peer)
    -- Verify SOCKS5 IPv4 (`ATYP = 0x01`) destinations are forwarded cleanly as `"a.b.c.d"`.
    revoked.set false
    let ipv4Req : ByteArray := ⟨#[5, 1, 0, 1, 142, 250, 74, 10, 1, 187]⟩
    let expectedUpstreamReq : ByteArray := ⟨#[5, 1, 0, 3, 13]⟩ ++ "142.250.74.10".toUTF8 ++ ⟨#[1, 187]⟩
    let peerV4 ← IO.asTask (prio := .dedicated) do
      let .ok fd ← tcpAcceptPoll gateway 5000 | throw (IO.userError "inner v4 connection missing")
      try
        expect fd ⟨#[5, 1, 0]⟩
        write fd ⟨#[5, 0]⟩
        expect fd expectedUpstreamReq
        write fd accepted
        expect fd "ping4".toUTF8
        write fd "pong4".toUTF8
      finally discard <| closeFd fd
    let goodV4 ← connect
    try
      login goodV4 user mac
      expect goodV4 ⟨#[1, 0]⟩
      write goodV4 ipv4Req
      expect goodV4 accepted
      write goodV4 "ping4".toUTF8
      expect goodV4 "pong4".toUTF8
    finally discard <| closeFd goodV4
    IO.ofExcept (← IO.wait peerV4)
    -- Verify SOCKS5 IPv6 (`ATYP = 0x04`) destinations are forwarded cleanly as `"2001:db8:0:0:0:0:0:1"`.
    let ipv6Req : ByteArray := ⟨#[5, 1, 0, 4, 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 187]⟩
    let ipv6Str := "2001:db8:0:0:0:0:0:1"
    let expectedV6Req : ByteArray := ⟨#[5, 1, 0, 3, ipv6Str.utf8ByteSize.toUInt8]⟩ ++ ipv6Str.toUTF8 ++ ⟨#[1, 187]⟩
    let peerV6 ← IO.asTask (prio := .dedicated) do
      let .ok fd ← tcpAcceptPoll gateway 5000 | throw (IO.userError "inner v6 connection missing")
      try
        expect fd ⟨#[5, 1, 0]⟩
        write fd ⟨#[5, 0]⟩
        expect fd expectedV6Req
        write fd accepted
        expect fd "ping6".toUTF8
        write fd "pong6".toUTF8
      finally discard <| closeFd fd
    let goodV6 ← connect
    try
      login goodV6 user mac
      expect goodV6 ⟨#[1, 0]⟩
      write goodV6 ipv6Req
      expect goodV6 accepted
      write goodV6 "ping6".toUTF8
      expect goodV6 "pong6".toUTF8
    finally discard <| closeFd goodV6
    IO.ofExcept (← IO.wait peerV6)
    -- Verify port `0` is rejected (`0x08` address/destination unsupported) before touching upstream.
    let zeroPortClient ← connect
    try
      login zeroPortClient user mac
      expect zeroPortClient ⟨#[1, 0]⟩
      write zeroPortClient ⟨#[5, 1, 0, 1, 127, 0, 0, 1, 0, 0]⟩
      expect zeroPortClient ⟨#[5, 8, 0, 1, 0, 0, 0, 0, 0, 0]⟩
    finally discard <| closeFd zeroPortClient
    -- Verify bracketed IPv6 HTTP `CONNECT [2001:db8::1]:443` parses and rejects port `0`.
    let some (cHost, cPort, cUser, cMac) :=
        parseConnect? "CONNECT [2001:db8::1]:443 HTTP/1.1\r\nHost: [2001:db8::1]:443\r\nProxy-Authorization: Basic b3BlbmFpJTJGYWNjdDptYWM=\r\n\r\n"
      | throw (IO.userError "bracketed IPv6 CONNECT failed to parse")
    unless cHost == "2001:db8::1" && cPort == 443 && cUser == "openai/acct" && cMac == "mac" do
      throw (IO.userError s!"unexpected bracketed IPv6 CONNECT fields: {cHost} {cPort} {cUser} {cMac}")
    if (parseConnect? "CONNECT [2001:db8::1]:0 HTTP/1.1\r\nProxy-Authorization: Basic b3BlbmFpJTJGYWNjdDptYWM=\r\n\r\n").isSome then
      throw (IO.userError "port 0 CONNECT must be rejected")
  finally
    listener.stop
    discard <| closeFd gateway

end OrbCore.AccountVpnRelayTests
