import OrbCore.ManagedAttackRelay

namespace OrbCore.ManagedAttackRelayTests

open LeanSys.WebSocket OrbCore.ManagedAttackRelay

private def check (ok : Bool) : IO Unit := do
  unless ok do throw (IO.userError "Nix binary relay test failed")

private def frame (op : WsOpcode) (data : String) (fin := true) : ByteArray :=
  (encodeFrame? ⟨fin, op, data.toUTF8⟩).getD ByteArray.empty

def run : IO Unit := do
  let sent ← IO.mkRef (#[] : Array WsFrame)
  let received ← IO.mkRef ByteArray.empty
  let time ← IO.mkRef 100
  let backpressure ← IO.mkRef true
  let request ← IO.mkRef true
  let mask := ByteArray.mk #[1, 2, 3, 4]
  let test : Link := {
    clock := time.get
    mask := pure (some mask)
    readClient := do
      if ← request.get then
        request.set false
        return .bytes "request".toUTF8
      return .idle
    readServer := pure .failed
    sendServer := fun wire => do
      let .ok (some (f, n)) := decodeFramePrefix wire true | return false
      sent.modify (·.push f)
      return n == wire.size
    sendClient := fun data pos => do
      if ← backpressure.get then
        backpressure.set false
        return some 0
      received.modify (· ++ data.extract pos (pos + 1))
      return some 1
  }
  let close := frame .close ""
  let wire := frame .binary "abc" false ++ frame .ping "ping" ++
    frame .continuation "def" ++ close
  let rest ← IO.mkRef (wire.extract 1 wire.size)
  let split := {test with readServer := do
      let data ← rest.get
      rest.set ByteArray.empty
      return .bytes data}
  check (← ManagedAttackRelay.run split (wire.extract 0 1) 105)
  check ((← received.get) == "abcdef".toUTF8)
  check ((← sent.get) == #[⟨true, .binary, "request".toUTF8⟩,
    ⟨true, .pong, "ping".toUTF8⟩, ⟨true, .close, ByteArray.empty⟩])
  let giant := ByteArray.mk #[130, 127, 0, 0, 0, 0, 0, 16, 0, 1]
  for bad in #[frame .text "bad", frame .continuation "orphan",
      frame .binary "unfinished" false ++ close, giant, ByteArray.mk #[130, 128, 0, 0, 0, 0],
      frame .binary "a" false ++ frame .binary "b", ByteArray.mk #[136, 2, 3, 243]] do
    check (!(← ManagedAttackRelay.run test bad 105))
  check (!(← ManagedAttackRelay.run {test with mask := pure none} close 105))
  check (!(← ManagedAttackRelay.run test close 100))
  let late := {test with readServer := do time.set 106; return .bytes close}
  check (!(← ManagedAttackRelay.run late ByteArray.empty 105))

end OrbCore.ManagedAttackRelayTests
