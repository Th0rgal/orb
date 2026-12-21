/- Binary Nix traffic only. No raw frame payloads in diagnostics. -/
import LeanSys.WebSocket

namespace OrbCore.ManagedAttackRelay

open LeanSys.WebSocket

def limit : Nat := 1048576

inductive Read where
  | idle
  | eof
  | bytes (chunk : ByteArray)
  | failed

structure Link where
  clock : IO Nat
  mask : IO (Option ByteArray)
  readClient : IO Read
  readServer : IO Read
  sendServer : ByteArray → IO Bool
  sendClient : ByteArray → Nat → IO (Option Nat)

private def emit (link : Link) (op : WsOpcode) (data : ByteArray) : IO Bool := do
  let some mask ← link.mask | return false
  unless mask.size == 4 do return false
  let some wire := encodeFrame? ⟨true, op, data⟩ (some mask) | return false
  link.sendServer wire

/-- Single writer per endpoint. Drain a pending payload before reading more
    TLS records while continuing to service upstream traffic. The caller
    owns both connections and must close them even on failure. -/
def run (link : Link) (initial : ByteArray) (finish : Nat) : IO Bool := do
  if initial.size > 65536 then return false
  let mut rx := initial
  let mut assembler := WsMessageAssembler.init limit
  let mut pending := ByteArray.empty
  let mut offset := 0
  let started ← link.clock
  if finish ≤ started || finish - started > 3600 then return false
  let stop := (← IO.monoMsNow) + (finish - started) * 1000
  while (← link.clock) < finish && (← IO.monoMsNow) < stop do
    if offset < pending.size then
      let some n ← link.sendClient pending offset | return false
      if n > pending.size - offset then return false
      offset := offset + n
      if n == 0 then IO.sleep 1
    if offset == pending.size then
      pending := ByteArray.empty
      offset := 0
      match decodeFramePrefix rx false (limit + 10) with
      | .error _ => return false
      | .ok (some (frame, consumed)) =>
        if frame.opcode == .text then return false
        let .ok (next, message) := assembler.pushFrame frame | return false
        assembler := next
        rx := rx.extract consumed rx.size
        match message with
        | some (.binary, payload) => pending := payload
        | some (.ping, payload) =>
          unless ← emit link .pong payload do return false
        | some (.close, payload) =>
          if assembler.inProgressOp?.isSome || !rx.isEmpty then return false
          unless payload.isEmpty || (payload.size ≥ 2 && payload.get! 0 == 3 &&
            payload.get! 1 == 232) do return false
          return ← emit link .close payload
        | some (.pong, _) | none => pure ()
        | _ => return false
      | .ok none =>
        match ← link.readServer with
        | .bytes chunk =>
          if chunk.isEmpty || chunk.size > 65536 || rx.size + chunk.size > limit + 65546 then
            return false
          rx := rx ++ chunk
        | .idle => pure ()
        | _ => return false
    match ← link.readClient with
    | .idle => pure ()
    | .failed => return false
    | .eof =>
      unless offset == pending.size && rx.isEmpty && assembler.inProgressOp?.isNone do return false
      return ← emit link .close ByteArray.empty
    | .bytes data =>
      if data.isEmpty || data.size > 65536 then return false
      unless ← emit link .binary data do return false
  return false

end OrbCore.ManagedAttackRelay
