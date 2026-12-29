/- Private worker installation. An exclusive first generation covers the
   guest check, all five bounded writes and the fixed install operation. -/
import OrbCore.ManagedAttackTransport

namespace OrbCore.ManagedAttackBootstrap

open OrbBin.Json OrbCore.ManagedAttackLease OrbCore.ManagedAttackTransport
open OrbCore.ManagedProvider

structure Channel where
  http : Transport
  put : String → ByteArray → IO (Option JVal)
  load : String → IO ByteArray
  digest : ByteArray → IO String
  native : String → IO Bool
  observe : String → IO (Option Activity)
  clock : IO Nat

def pins : Array String := #[
  "6c6d4bc190a0481f1d2afd335d8c42ce078dc3e61b4084ec0fad5f89536efe25",
  "26d43940d7114f29410b62f295aceccf36a143851204ae6dea1fe0f3e0d6ceb0",
  "9136606ad321275d241a72daef04e338a8b73b07818a008bd151644897ba7a3e",
  "984be8c159944b0803ff8041c34f66b5e44d596cbd9b1c65b50f34b9e7497231",
  "1ec6668083e86c08edbf872bb6b2855a7c28031a149304072a3b5876939d5d40"]

def scriptPin := "43b8135eef331a86158945d95c3a10f5b4fc74e6b813ea2b776e2d21a9b5bbec"

private def field (obj : JVal) (key : String) : Option JVal := do
  let fields ← obj.asObj?
  let [(_, value)] := (fields.filter (·.1 == key)).toList | none
  return value

def acknowledged (reply : JVal) (path : String) (size : Nat) : Bool := Id.run do
  let some envelope := reply.asObj? | return false
  if envelope.any (·.1 == "error") then return false
  let some result := field reply "ok" | return false
  return field result "path" == some (.str path) && field result "bytes" == some (.nat size)

private def execute (c : Channel) (machine : String) (body : JVal) (expected : String)
    (timeout : UInt32) : IO Bool := do
  let .ok (200, reply) ← c.http {
    method := "POST"
    path := "/sandboxes/" ++ machine ++ "/exec"
    body := some body
    timeoutMs := timeout
  } | return false
  return matchesChallenge reply expected

private def send (c : Channel) (machine nonce : String) (probe : JVal) (untilSec : Nat) :
    IO Bool := do
  let script ← c.load "nix_worker_bootstrap.sh"
  unless script.size == 1432 && (← c.digest script) == scriptPin do return false
  let some text := String.fromUTF8? script | return false
  unless (← c.clock) + 10 ≤ untilSec do return false
  unless ← execute c machine probe nonce 8000 do return false
  for i in [:pins.size] do
    let part ← c.load s!"part-00{i}"
    let size := if i == 4 then 4182574 else 15728640
    unless part.size == size && (← c.digest part) == pins[i]! do return false
    unless (← c.clock) + 30 ≤ untilSec do return false
    let path := s!"/tmp/leanci-worker-00{i}"
    let some reply ← c.put (s!"/sandboxes/{machine}/files?path=%2Ftmp%2Fleanci-worker-00{i}") part
      | return false
    unless acknowledged reply path size do return false
  unless (← c.clock) + 95 ≤ untilSec do return false
  -- Keep verification progress out of the response. Require the script's
  -- own successful exit before printing the fixed marker.
  let command := "set -e\n(\n" ++ text ++ "\n) >/dev/null 2>&1\necho leanci-nix-worker-verified"
  execute c machine (.obj #[("command", .str command), ("timeout_ms", .nat 90000)])
    "leanci-nix-worker-verified" 95000

/-- Fail closed on ambiguous transport or activity. An unconfirmed install
    retains its generation for monitored teardown, never an automatic retry. -/
def install (query : Query) (c : Channel) (tenant request nonce : String) : IO Bool := do
  try
    let some probe := challenge nonce | return false
    let some binding ← lookup query request tenant | return false
    unless ← c.native binding.machine do return false
    let now ← c.clock
    let untilSec := now + 270
    unless untilSec ≤ binding.deadline do return false
    let .ok rows ← query firstInstallSql #[request, tenant, binding.machine,
      toString now, toString untilSec] | return false
    unless rows.size == 2 && rows[1]? == some #["1"] do return false
    unless ← send c binding.machine nonce probe untilSec do return false
    let some activity ← c.observe binding.machine | return false
    let finished ← c.clock
    unless now ≤ finished && finished < untilSec do return false
    finishInstall query request tenant binding.machine scriptPin finished activity
  catch _ => return false

end OrbCore.ManagedAttackBootstrap
