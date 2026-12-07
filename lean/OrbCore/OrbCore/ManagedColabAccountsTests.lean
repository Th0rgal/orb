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

end OrbCore.ManagedColabAccountsTests
