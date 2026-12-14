import OrbCore.ManagedColabAccounts

namespace OrbCore.ManagedColabAccountsTests

open OrbCore.ManagedColabAccounts OrbBin.Json

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"Colab accounts: {label}")

def run : IO Unit := do
  check (colabApiBases "http://127.0.0.1:8790/v1/" == ("http://127.0.0.1:8790/v1", "http://127.0.0.1:8790") &&
    colabApiBases "https://colab.example" == ("https://colab.example", "https://colab.example"))
    "the callback goes to colab-api's origin, the API to /v1"

  check (callbackParams? "http://127.0.0.1:8790/auth/callback?state=ab12&code=4%2F0AbC-d_e&scope=email%20openid" ==
      some ("4%2F0AbC-d_e", "ab12") &&
    callbackParams? "  http://127.0.0.1:8790/auth/callback?code=x&state=y#frag  " == some ("x", "y"))
    "code and state come from the pasted address, still percent-encoded"
  check (callbackParams? "4/0AbC" == none && callbackParams? "http://h/cb?code=x" == none &&
    callbackParams? "http://h/cb?code=x&state=y&code=z%26evil=1" == some ("x", "y") &&
    callbackParams? "http://h/cb?code=a%26b&state=y z" == none &&
    callbackParams? "http://h/cb?code=a&state=y&#x" == some ("a", "y"))
    "anything but a redirect address with a plain code and state is refused"

  let usage := usageByAccount #[("r-1~a@x", 10, 1), ("r-2~a@x", 5, 3), ("r-3~b@x", 7, 0), ("r-4", 99, 1), ("r-5~", 1, 1)]
  check (usage == #[("a@x", 2, 1, 15), ("b@x", 1, 1, 7)]) "usage groups by the account part of the runtime ID"

  let accounts : JVal := .obj #[("accounts", .arr #[
    .obj #[("email", .str "a@x"), ("usable", .bool true), ("needs_login", .bool false), ("cooldown_secs", .nat 0), ("last_error", .str "")],
    .obj #[("email", .str "b@x"), ("usable", .bool false), ("needs_login", .bool true), ("cooldown_secs", .nat 0), ("last_error", .str "invalid_grant")]])]
  let accelerators : JVal := .obj #[("accounts", .arr #[.obj #[("account", .str "a@x"), ("tier", .str "SUBSCRIPTION_TIER_PRO_PLUS"),
    ("ccu", .obj #[("ccu_milli", .nat 2500000), ("burn_milli_per_hour", .nat 0),
      ("eligible_gpus", .arr #[.str "H100", .str "A100"]), ("eligible_tpus", .arr #[.str "V6E1", .str "V5E1"])])]])]
  let view := accountsView accounts (some accelerators) usage
  let rows := (view.fieldArr? "accounts").getD #[]
  check (rows.size == 2 && rows[0]!.fieldNat? "priority" == some 1 && rows[1]!.fieldNat? "priority" == some 2 &&
    rows[0]!.fieldStr? "tier" == some "SUBSCRIPTION_TIER_PRO_PLUS" && (rows[1]!.field? "tier") == some .null &&
    ((rows[0]!.field? "quota").bind (·.fieldNat? "ccu_milli")) == some 2500000 &&
    ((rows[0]!.field? "quota").bind (·.fieldNat? "plan_ccu_milli")) == some 2500000 &&
    (rows[1]!.field? "quota") == some .null &&
    planCcuMilli (some "SUBSCRIPTION_TIER_FREE") 66842 == 100000 &&
    planCcuMilli (some "SUBSCRIPTION_TIER_FREE") 0 == 0 &&
    rows[1]!.fieldBool? "needs_login" == some true &&
    ((rows[0]!.field? "usage").bind (·.fieldNat? "runtimes_30d")) == some 2 &&
    view.fieldBool? "supports_order" == some false)
    "rows keep the pool order as priority, with tier, quota and usage; an old colab-api has no controls"
  let newer : JVal := .obj #[("accounts", .arr #[.obj #[("email", .str "a@x"), ("disabled", .bool true)]])]
  check ((accountsView newer none #[]).fieldBool? "supports_disable" == some true &&
    (((accountsView newer none #[]).fieldArr? "accounts").getD #[])[0]!.fieldBool? "disabled" == some true)
    "a colab-api that reports `disabled` offers disable and order"

  check (validOrder #["a", "b", "c"] #["c", "a", "b"] && !validOrder #["a", "b"] #["a"] &&
    !validOrder #["a", "b"] #["a", "a"] && !validOrder #["a", "b"] #["a", "b", "z"])
    "an order lists every pool account exactly once"

  let acc : JVal := .obj #[("accounts", .arr #[.obj #[("account", .str "a@x"), ("tier", .str "SUBSCRIPTION_TIER_FREE")]])]
  check (staleKeepingTiers (some (123456, .null, none, some acc)) == some (0, .null, none, some acc) &&
    staleKeepingTiers none == none)
    "a pool change forces a fresh availability read but keeps the tiers it listed"

  -- SWR + singleflight contract: concurrent cold reads share 1 fetch; warm (<60s) and stale (>60s)
  -- reads return last-known availability & CCU quota immediately (<15 ms) while refreshing once in background.
  let clock ← IO.mkRef (1000 : Nat)
  let swrCache ← IO.mkRef none
  let swrHub ← OrbCore.ManagedProvider.newColabPoolSwrHub
  let accelHits ← IO.mkRef (0 : Nat)
  let ccuVal ← IO.mkRef (2500000 : Nat)
  let slowMs ← IO.mkRef (0 : UInt32)
  let mockApi : OrbCore.ManagedProvider.Transport := fun req => do
    let d ← slowMs.get
    if d > 0 then IO.sleep d
    if req.method == "GET" && req.path == "/accounts" then
      return .ok (200, .obj #[("accounts", .arr #[
        .obj #[("email", .str "a@x"), ("usable", .bool true), ("needs_login", .bool false), ("disabled", .bool false)]])])
    if req.method == "GET" && req.path == "/notebooks" then
      return .ok (200, .obj #[("notebooks", .arr #[])])
    if req.method == "GET" && req.path == "/accelerators" then
      accelHits.modify (· + 1)
      let bal ← ccuVal.get
      return .ok (200, .obj #[("accounts", .arr #[
        .obj #[("account", .str "a@x"), ("tier", .str "SUBSCRIPTION_TIER_PRO_PLUS"),
          ("ccu", .obj #[("ccu_milli", .nat bal), ("burn_milli_per_hour", .nat 0),
            ("eligible_gpus", .arr #[.str "H100", .str "T4"]), ("eligible_tpus", .arr #[])]),
          ("available", .arr #[.obj #[("accelerator", .str "H100"), ("eligible", .bool true)]])]])])
    return .ok (404, .obj #[("error", .str "not_found")])
  slowMs.set 40
  let coldTasks ← (Array.range 6).mapM fun _ => IO.asTask (prio := .dedicated) do
    OrbCore.ManagedProvider.readColabSnapshotSwr swrHub swrCache mockApi 60000 clock.get
  for t in coldTasks do
    let .ok (.ok (_, _, some x)) ← IO.wait t | throw (IO.userError "cold singleflight read failed")
    check (((x.fieldArr? "accounts").bind (·[0]?) |>.bind (·.field? "ccu") |>.bind (·.fieldNat? "ccu_milli")) == some 2500000)
      "cold singleflight returns initial CCU balance"
  check ((← accelHits.get) == 1) "6 concurrent cold reads deduplicate onto 1 upstream /accelerators fetch"

  -- Warm read (<60s): 0 upstream calls and <15 ms even when upstream would sleep 250 ms.
  slowMs.set 250
  clock.set 30000
  let tWarm0 ← IO.monoMsNow
  let .ok (_, _, some warmX) ← OrbCore.ManagedProvider.readColabSnapshotSwr swrHub swrCache mockApi 60000 clock.get
    | throw (IO.userError "warm SWR read failed")
  let warmElapsed := (← IO.monoMsNow) - tWarm0
  check (warmElapsed < 15 && (← accelHits.get) == 1 &&
    ((warmX.fieldArr? "accounts").bind (·[0]?) |>.bind (·.field? "ccu") |>.bind (·.fieldNat? "ccu_milli")) == some 2500000)
    s!"warm SWR read completes in <15 ms ({warmElapsed} ms) with 0 upstream calls"

  -- Stale read (>60s): returns last-known 2500000 immediately (<15 ms) and refreshes to 1900000 once in background.
  ccuVal.set 1900000
  slowMs.set 120
  clock.set 75000
  let tStale0 ← IO.monoMsNow
  let staleTasks ← (Array.range 4).mapM fun _ => IO.asTask (prio := .dedicated) do
    OrbCore.ManagedProvider.readColabSnapshotSwr swrHub swrCache mockApi 60000 clock.get
  let mut staleVals : Array (Option Nat) := #[]
  for t in staleTasks do
    let .ok (.ok (_, _, some sx)) ← IO.wait t | throw (IO.userError "stale SWR read failed")
    staleVals := staleVals.push ((sx.fieldArr? "accounts").bind (·[0]?) |>.bind (·.field? "ccu") |>.bind (·.fieldNat? "ccu_milli"))
  let staleElapsed := (← IO.monoMsNow) - tStale0
  check (staleElapsed < 15 && staleVals.all (· == some 2500000))
    s!"stale SWR read returns last-known quota in <15 ms ({staleElapsed} ms) without blocking on 120 ms upstream"
  -- Joining via ensureColabRefreshTask would start a second probe if the
  -- stale refresh already finished, or mask a missing background launch.
  let pending ← swrHub.mu.atomically do return (← get).inFlight?
  if let some (_, task) := pending then
    let .ok (.ok _) ← IO.wait task | throw (IO.userError "background Colab refresh failed")
  check (((← swrCache.get).map Prod.fst) == some 75000 && (← accelHits.get) == 2)
    "stale reads alone publish the new snapshot with one new probe"
  clock.set 76000
  let .ok (_, _, some refreshedX) ← OrbCore.ManagedProvider.readColabSnapshotSwr swrHub swrCache mockApi 60000 clock.get
    | throw (IO.userError "post-refresh SWR read failed")
  check ((← accelHits.get) == 2 &&
    ((refreshedX.fieldArr? "accounts").bind (·[0]?) |>.bind (·.field? "ccu") |>.bind (·.fieldNat? "ccu_milli")) == some 1900000)
    "concurrent stale reads trigger 1 deduplicated background refresh and update cached quota"

end OrbCore.ManagedColabAccountsTests
