/-
  Antigravity VPN login sync (2026-12-01, mission 4a5c09d0): a wake-up and three "approved"
  messages dispatched one mission at once and the wake-up failed with a bare
  `antigravity_vpn_login_sync_failed`. These replay that order of events against the sync helper.
-/
import OrbCore.NodeLoginSync

namespace OrbCore.NodeLoginSyncTests

open OrbCore.NodeLoginSync OrbBin.Json

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"node login sync: {label}")

private def errBody (code : String) : Option JVal := some (.obj #[("error", .str code)])

/-- A scripted node: answers in order, counts calls and the most writers ever in flight at once. -/
private structure Script where
  answers  : IO.Ref (List Attempt)
  calls    : IO.Ref Nat
  inflight : IO.Ref Nat
  maxSeen  : IO.Ref Nat

private def Script.new (answers : List Attempt) : IO Script := do
  return { answers := ← IO.mkRef answers, calls := ← IO.mkRef 0, inflight := ← IO.mkRef 0, maxSeen := ← IO.mkRef 0 }

private def Script.attempt (s : Script) (holdMs : Nat := 0) : IO Attempt := do
  s.calls.modify (· + 1)
  let n ← s.inflight.modifyGet fun n => (n + 1, n + 1)
  s.maxSeen.modify (max n)
  if holdMs > 0 then IO.sleep holdMs.toUInt32
  s.inflight.modify (· - 1)
  s.answers.modifyGet fun
    | a :: rest => (a, rest)
    | [] => (.ok, [])

def run : IO Unit := do
  -- Classification: what the node said, reduced to a loggable reason.
  check (classify (.ok (200, none)) == Attempt.ok) "2xx is success"
  check ((classify (.ok (409, errBody "managed_auth_local_only"))).reason == "http_409_managed_auth_local_only")
    "node error code is carried"
  check (!(classify (.ok (409, errBody "managed_auth_local_only"))).transient) "a local-only node is permanent"
  check ((classify (.ok (409, none))).transient) "a bare 409 is transient"
  check ((classify (.ok (423, none))).transient && (classify (.ok (429, none))).transient &&
    (classify (.ok (503, errBody "write_failed"))).transient) "423, 429 and 5xx are transient"
  check (!(classify (.ok (400, errBody "bad_request"))).transient && !(classify (.ok (401, none))).transient)
    "400 and 401 are permanent"
  check ((classify (.error "HTTP connect timed out after 8000ms to ashur:7979")).reason == "timeout") "timeout"
  check ((classify (.error "connection reset by peer")).reason == "transport") "transport"
  check ((classify (.ok (500, errBody "Bearer sk-secret value"))).reason == "http_500")
    "a node code that is not snake case is dropped, never logged"
  check (transientDispatchError (syncFailedPrefix ++ "timeout") &&
    !transientDispatchError (syncFailedPrefix ++ "http_409_managed_auth_local_only") &&
    transientDispatchError "antigravity_vpn_login_sync_failed:http_409" &&
    transientDispatchError "antigravity_vpn_login_sync_failed:timeout" &&
    transientDispatchError "antigravity_vpn_login_sync_failed:http_500_write_failed" &&
    !transientDispatchError "antigravity_vpn_login_sync_failed:http_409_managed_auth_local_only" &&
    !transientDispatchError "antigravity_vpn_login_sync_failed:http_400_bad_request" &&
    !transientDispatchError "antigravity_vpn_login_unavailable") "transient dispatch errors"

  let locks ← newKeyedLocks
  let sleeps ← IO.mkRef (#[] : Array Nat)
  let fakeSleep := fun (ms : Nat) => sleeps.modify (·.push ms)
  let logs ← IO.mkRef (#[] : Array String)
  let log := fun (l : String) => logs.modify (·.push l)

  -- One transient 409, then success: the dispatch goes through after a single short wait.
  let s1 ← Script.new [.status 409 "", .ok]
  let r1 ← syncWithRetry locks "ashur/a1" s1.attempt fakeSleep log
  check (r1 matches .ok ()) "409 then 200 succeeds"
  check ((← s1.calls.get) == 2 && (← sleeps.get) == #[400]) "one retry after 400 ms"
  check ((← logs.get).size == 1) "the retry is logged once"

  -- Permanent refusal: no retry, the reason reaches the error.
  sleeps.set #[]
  let s2 ← Script.new [.status 409 "managed_auth_local_only"]
  let r2 ← syncWithRetry locks "ashur/a1" s2.attempt fakeSleep log
  check ((r2 matches .error "http_409_managed_auth_local_only") && (← s2.calls.get) == 1 && (← sleeps.get).isEmpty)
    "a permanent refusal is not retried"

  -- Node unreachable: three bounded tries, then the reason.
  sleeps.set #[]
  let s3 ← Script.new [.noAnswer "transport", .noAnswer "transport", .noAnswer "timeout"]
  let r3 ← syncWithRetry locks "ashur/a1" s3.attempt fakeSleep log
  check ((r3 matches .error "timeout") && (← s3.calls.get) == 3 && (← sleeps.get) == #[400, 1500])
    "three tries within about 2 s of backoff"

  -- The overlap: a wake-up and three user messages sync the same (node, slot) at once.
  let s4 ← Script.new [.ok, .ok, .ok, .ok]
  let racers ← (List.range 4).mapM fun _ =>
    IO.asTask (prio := .dedicated) (syncWithRetry locks "ashur/a1" (s4.attempt 40) fakeSleep log)
  let mut allSynced := true
  for t in racers do
    match ← IO.wait t with
    | Except.ok (Except.ok ()) => pure ()
    | _ => allSynced := false
  check allSynced "every overlapping dispatch syncs"
  check ((← s4.maxSeen.get) == 1 && (← s4.calls.get) == 4) "same-slot syncs never run at once"

  -- Different slots or nodes do not wait on each other.
  let s5 ← Script.new [.ok, .ok]
  let a ← IO.asTask (prio := .dedicated) (syncWithRetry locks "ashur/a1" (s5.attempt 200) fakeSleep log)
  let b ← IO.asTask (prio := .dedicated) (syncWithRetry locks "uruk/a1" (s5.attempt 200) fakeSleep log)
  discard <| IO.wait a
  discard <| IO.wait b
  check ((← s5.maxSeen.get) == 2) "different keys run in parallel"

end OrbCore.NodeLoginSyncTests
