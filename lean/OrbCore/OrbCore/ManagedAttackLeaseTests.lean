import OrbBin.Sqlite
import OrbCore.ManagedAttackLease

namespace OrbCore.ManagedAttackLeaseTests

open OrbBin.Sqlite OrbBin.Json OrbCore.ManagedAttackLease

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError ("Attack Compute lease: " ++ label))

private def lease (digit : Char) : Reservation := {
  owner := "fixture"
  request := String.ofList (List.replicate 64 digit)
  pool := .production
  issued := 100
  validUntil := 130
  deadline := 700
  available := 30000
  ceiling := 2500
  ancillary := 100
  prepaidOnly := true
  enforcedExpiry := true
  enforcedCeiling := true
}

private def openJournal (path : String) : IO SqliteDb := do
  let .ok db ← openSqliteDb path createSql | throw (IO.userError "test journal unavailable")
  return db

private def query (db : SqliteDb) : Query := fun sql params =>
  db.mu.atomically do
    if ← db.closedRef.get then return .error "closed"
    sqliteQueryRowsRaw db.handle sql params

def run (root : String) : IO Unit := do
  let path := root ++ "/attack-lease.sqlite"
  let a := lease 'a'
  let b := lease 'b'
  let c := lease 'c'
  let calls ← IO.mkRef (0 : Nat)
  let clock := pure 105
  let lost := fun (_ : String) (_ : JVal) => do
    calls.modify (· + 1)
    throw (IO.userError "private provider data")
  check (!valid {a with issued := 86399, validUntil := 86409, deadline := 86401} 86399)
    "cross-day lease"
  check (valid {a with pool := .qualification, ceiling := 1914} 105) "qualification hold"
  check (!valid {a with pool := .qualification, ceiling := 1913} 105) "short qualification hold"
  check (!valid {a with ceiling := 1914} 105) "production undercharge"
  let edge ← openJournal (root ++ "/attack-edge.sqlite")
  try
    let time ← IO.mkRef 105
    let advance := do
      let now ← time.get
      time.set 130
      pure now
    let .error code ← launchOnce (query edge) advance lost a
      | throw (IO.userError "expired quote launched")
    check (code == "attack_expired_after_claim" && (← calls.get) == 0) "post-claim expiry"
    let duplicate := fun (_ : String) (_ : JVal) =>
      pure (some (JVal.obj #[("ok", .obj #[("id", .str "x"), ("id", .str "y")])]))
    check (!(← launchOnce (query edge) clock duplicate b).isOk) "ambiguous identity"
    check ((← lookup (query edge) b.request b.owner).isNone) "ambiguous binding"
    check (!(← claim (query edge) c 106)) "ambiguous launch refunded"
  finally
    closeSqliteDb edge
  let db ← openJournal path
  try
    for bad in #[{a with prepaidOnly := false}, {a with enforcedExpiry := false},
                 {a with enforcedCeiling := false}, {a with ceiling := 2100},
                 {a with validUntil := 105}, {a with request := "bad"}] do
      check (!(← launchOnce (query db) clock lost bad).isOk) "bad quote accepted"
    check ((← calls.get) == 0) "invalid request reached network"
    let .error code ← launchOnce (query db) clock lost a
      | throw (IO.userError "lost response succeeded")
    check (code == "attack_launch_uncertain") "upstream diagnostics leaked"
  finally
    closeSqliteDb db
  let reopened ← openJournal path
  try
    let sql := query reopened
    check (!(← launchOnce sql clock lost a).isOk && (← calls.get) == 1) "replayed lost POST"
    let .ok machine ← launchOnce sql clock (fun key payload => do
      check (key == b.request && payload == body 595 .production) "unbound launch"
      return some (.obj #[("ok", .obj #[("id", .str "sbx_123")])])) b
      | throw (IO.userError "valid launch rejected")
    check (machine == "sbx_123" && !(← claim sql c 106)) "concurrency limit"
    check ((← lookup sql b.request b.owner) == some ⟨machine, 700⟩) "lost binding"
    check ((← lookup sql b.request "other").isNone) "cross-tenant lookup"
    check ((← lookup sql a.request a.owner).isNone) "unknown machine"
    check (!(← settle sql b.request b.owner "wrong" "r1" 40 true true)) "wrong machine"
    let start := enter sql b.request b.owner machine
    let finish := leave sql b.request b.owner machine
    let drain := beginDrain sql b.request b.owner machine
    let idle := fun t => Activity.mk t 105 0 0 0
    check ((← start 106 701).isNone) "work exceeds deadline"
    let some first ← start 106 600 | throw (IO.userError "first session refused")
    check ((← start 107 600).isNone) "shared private worker"
    check (!(← drain 300 (idle 300))) "drain during active session"
    check (!(← settle sql b.request b.owner machine "r1" 40 true true)) "active settlement"
    for sample in #[idle 299, ⟨300, 301, 0, 0, 0⟩, ⟨300, 105, 1, 0, 0⟩,
                    ⟨300, 105, 0, 1, 0⟩, ⟨300, 105, 0, 0, 1⟩] do
      check (!(← finish first 300 sample)) "unverified quiescence"
    check (← finish first 300 (idle 300)) "session release"
    let some second ← start 301 600 | throw (IO.userError "second session refused")
    check (!(← finish first 302 (idle 302))) "stale session release"
    check (← finish second 303 (idle 303)) "second release"
    check (!(← drain 482 (idle 482))) "early drain"
    check (!(← drain 483 ⟨483, 400, 0, 0, 0⟩)) "recent activity"
    check (!(← drain 483 ⟨483, 303, 0, 0, 1⟩)) "build in progress"
    check (!(← beginDrain sql b.request "other" machine 483 (idle 483))) "wrong owner drain"
    check (← drain 483 (idle 483)) "idle boundary"
    check (!(← drain 484 (idle 484))) "duplicate drain"
    check ((← start 484 600).isNone) "admission after drain"
    check (!(← settle sql b.request "other" machine "r1" 40 true true)) "wrong tenant"
    check (!(← settle sql b.request b.owner machine "r1" 40 false true)) "still running"
    check (!(← settle sql b.request b.owner machine "r1" 40 true false)) "provisional charge"
    check (← settle sql b.request b.owner machine "r1" 40 true true) "final charge"
    check ((← lookup sql b.request b.owner).isNone) "settled binding reused"
    check (← settle sql b.request b.owner machine "r1" 40 true true) "receipt replay"
    check (!(← settle sql b.request b.owner machine "r1" 41 true true)) "conflicting charge"
    check (!(← claim sql {c with ceiling := 7500} 106)) "daily total omitted unsettled hold"
    let .ok _ ← launchOnce sql clock (fun _ _ =>
      pure (some (.obj #[("ok", .obj #[("id", .str "sbx_456")])]))) c
      | throw (IO.userError "released slot unavailable")
    check (!(← settle sql c.request c.owner "sbx_456" "r1" 40 true true)) "reused receipt"
    check (← settle sql c.request c.owner "sbx_456" "r2" 2501 true true) "overrun hidden"
    check (!(← claim sql {lease 'd' with pool := .qualification} 107)) "overrun bypass"
  finally
    closeSqliteDb reopened

end OrbCore.ManagedAttackLeaseTests
