import OrbCore.ManagedAttackTunnel

namespace OrbCore.ManagedAttackTransportTests

open OrbCore.ManagedAttackTransport OrbCore.ManagedAttackLease OrbCore.Store OrbBin.Json

private def check (ok : Bool) : IO Unit := do
  unless ok do throw (IO.userError "Attack Compute scoped transport test failed")

def run (root : String) : IO Unit := do
  let .ok db ← openSqliteDb (root ++ "/attack-transport.sqlite") createSql
    | throw (IO.userError "test journal unavailable")
  try
    let file := "/tmp/leanci-worker-000"
    let ack := fun (fields : Array (String × JVal)) =>
      ManagedAttackBootstrap.acknowledged (.obj #[("ok", .obj fields)]) file 15728640
    let fields := #[("path", JVal.str file), ("bytes", .nat 15728640)]
    check (ack fields)
    check (!ack (fields.push ("bytes", .nat 15728640)))
    check (!ack #[("path", .str "wrong"), ("bytes", .nat 15728640)])
    check (!ack #[("path", .str file), ("bytes", .nat 0)])
    let time ← IO.mkRef 105
    let lookups ← IO.mkRef (0 : Nat)
    let calls ← IO.mkRef (0 : Nat)
    let nonce := "0123456789abcdef0123456789abcdef"
    let r : Reservation := ⟨"fixture", String.ofList (List.replicate 64 'f'),
      .qualification, 100, 130, 700, 30000, 2500, 100, true, true, true⟩
    let resolve : Resolve := fun name => do
      lookups.modify (· + 1)
      check (name == ManagedAttackPreflight.vaultName)
      return .ok "synthetic"
    let fields := #[("exit_code", JVal.nat 0), ("stdout", .str (nonce ++ "\n")),
      ("stderr", .str ""), ("timed_out", .bool false), ("truncated", .bool false)]
    let reply := JVal.obj #[("ok", .obj fields)]
    check (!matchesChallenge reply "different")
    check (!matchesChallenge (.obj #[("ok", .obj (fields.push ("stdout", .str "duplicate")))]) nonce)
    check (!matchesChallenge (.obj #[("ok", .obj fields), ("error", .null)]) nonce)
    let mode := fun (name : String) => JVal.obj #[("ok", .obj #[("billing_mode", .str name)])]
    let billing ← IO.mkRef (mode "locked")
    let limits := fun (memory cpuBusy memoryBusy running : Nat) =>
      JVal.obj #[("ok", .obj #[("limits", .obj #[
        ("max_cpus_per_sandbox", .nat 32), ("max_memory_mib_per_sandbox", .nat memory),
        ("max_concurrent_vcpus", .nat 64), ("max_concurrent_memory_mib", .nat 262144),
        ("max_concurrent_sandboxes", .nat 2), ("max_timeout_ms", .nat 600000)]),
        ("usage", .obj #[("running_vcpus", .nat cpuBusy), ("running_memory_mib", .nat memoryBusy),
          ("running_sandboxes", .nat running)])])]
    let quota ← IO.mkRef JVal.null
    let factory : Factory := fun base key req => do
      calls.modify (· + 1)
      check (base == "https://app.attackcompute.ai/api/v1" && key == "synthetic" && req.headers.isEmpty)
      match req.method, req.path with
      | "GET", "/limits" => return .ok (200, ← quota.get)
      | "GET", "/billing/status" =>
        check (req.body.isNone && req.idempotencyKey.isEmpty && req.timeoutMs == 5000)
        return .ok (200, ← billing.get)
      | "POST", "/sandboxes" =>
        check (req.idempotencyKey == r.request && req.body == some (body 595 .qualification))
        return .ok (201, .obj #[("ok", .obj #[("id", .str "owned")])])
      | "POST", "/sandboxes/owned/exec" =>
        check (req.body == challenge nonce && req.idempotencyKey.isEmpty)
        return .ok (200, reply)
      | "DELETE", "/sandboxes/owned" => return .ok (200, .obj #[("ok", .bool true)])
      | _, _ => throw (IO.userError "unapproved operation")
    let observe := fun (machine : String) => do
      check (machine == "owned")
      return some (Activity.mk (← time.get) 105 0 0 0)
    for (owner, mission, managed) in #[(false,false,false), (true,true,false), (true,false,true)] do
      check ((← qualification owner mission managed resolve factory db time.get r.owner observe).isNone)
    check ((← lookups.get) == 0)
    check ((← reads true false false (fun _ => pure (.ok "bad\nvalue")) factory).isNone)
    let some read ← reads true false false resolve factory | throw (IO.userError "missing reads")
    check ((← read .limits).isSome)
    let bind := qualification true false false resolve factory db time.get
    let some svc ← bind r.owner observe | throw (IO.userError "missing service")
    let some other ← bind "other" observe | throw (IO.userError "missing fixture")
    check (!(← other.start r).isOk)
    check (!(← svc.start {r with pool := .production}).isOk)
    check ((← calls.get) == 1)
    let refused := #[mode "locked", mode "postpaid_metered", mode "unknown", JVal.null,
      .obj #[("ok", .obj #[("billing_mode", .str "grant_capped"), ("billing_mode", .str "locked")])],
      .obj #[("ok", .obj #[("billing_mode", .str "grant_capped")]), ("error", .null)]]
    for denied in refused do
      billing.set denied
      let .error "attack_billing_refused" ← svc.start r
        | throw (IO.userError "billing mode bypass")
    check ((← calls.get) == 1 + refused.size)
    billing.set (mode "grant_capped")
    let insufficient := #[JVal.null, limits 65535 0 0 0, limits 131072 33 0 0,
                        limits 131072 0 196609 0, limits 131072 0 0 2]
    for denied in insufficient do
      quota.set denied
      let .error "attack_quota_refused" ← svc.start r
        | throw (IO.userError "quota bypass")
    let exact := limits 131072 32 131072 1
    check (ManagedAttackPreflight.workerQuota (some exact) 601 == some false)
    check (ManagedAttackPreflight.workerQuota (some exact) 600 == some true)
    quota.set (limits 65536 32 196608 1)
    check ((← svc.start r).isOk)
    billing.set (mode "locked")
    check (!(← other.probe r.request nonce))
    check (!(← other.cleanup r.request).isOk)
    check (!(← svc.probe r.request (nonce ++ " ")))
    check ((← calls.get) == 4 + refused.size + 2 * insufficient.size)
    check (← svc.probe r.request nonce)
    time.set 284
    check (!(← svc.cleanup r.request).isOk)
    time.set 285
    check ((← svc.cleanup r.request).isOk)
    check (!(← svc.probe r.request nonce))
    check ((← calls.get) == 6 + refused.size + 2 * insufficient.size)
    let query := execParamQuery db
    let fresh := {r with request := String.ofList (List.replicate 64 'e')}
    let bound ← launchOnce query (pure 105) (fun _ _ =>
      pure (some (.obj #[("ok", .obj #[("id", .str "isolated")])]))) fresh
    check bound.isOk
    let upgrades ← IO.mkRef (0 : Nat)
    let service : ManagedAttackTunnel.Service := {
      clock := pure 106
      ready := fun machine => pure (machine == "isolated")
      observe := fun _ => pure (some ⟨106, 106, 0, 0, 0⟩)
      transfer := fun path deadline => do
        upgrades.modify (· + 1)
        return path == "/api/v1/sandboxes/isolated/ports/17432/tunnel" && deadline == 500
    }
    let connect := ManagedAttackTunnel.run query service
    check (!(← connect fresh.owner fresh.request 500))
    let .ok rows ← query firstInstallSql #[fresh.request, fresh.owner, "isolated", "105", "375"]
      | throw (IO.userError "install admission")
    check (rows.size == 2)
    let complete := finishInstall query fresh.request fresh.owner "isolated" ManagedAttackBootstrap.scriptPin 106
    check (!(← complete ⟨106, 106, 0, 1, 0⟩))
    check (!(← connect fresh.owner fresh.request 500))
    check (← complete ⟨106, 106, 0, 0, 0⟩)
    check ((← enterVerified query fresh.request fresh.owner "isolated" fresh.request 106 500).isNone)
    check (!(← connect "other" fresh.request 500))
    check (!(← connect fresh.owner fresh.request 701))
    check ((← upgrades.get) == 0)
    check (← connect fresh.owner fresh.request 500)
    check ((← upgrades.get) == 1)
  finally
    closeSqliteDb db

end OrbCore.ManagedAttackTransportTests
