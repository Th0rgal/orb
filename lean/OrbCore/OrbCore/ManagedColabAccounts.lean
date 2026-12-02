/-
  The Google accounts behind the Colab provider, for an operator in Configure:
  list them with their state and what they rented, add or reconnect one through
  OAuth, clear a cooldown, remove one, and (with a colab-api that supports it)
  disable one or change the order they are tried in.

  `colab-api` owns the pool (`accounts.json`, order = priority); Core only
  forwards to it and adds per-account usage from its own machine rows, whose
  provider ID is `<runtime>~<account email>`. Refresh tokens never leave
  colab-api. Docs: `docs/specs/managed-colab-accounts.md`.
-/
import OrbCore.Managed

namespace OrbCore.ManagedColabAccounts

open OrbBin.Json OrbBin.HttpClient OrbCore.Store OrbCore.Managed OrbCore.ManagedProvider

/-- Base URL of `colab-api`'s `/v1` API and of its origin (`/auth/callback` lives there). -/
def colabApiBases (raw : String) : String × String :=
  let base := String.intercalate "/" ((raw.trimAscii.toString.splitOn "/").reverse.dropWhile (·.isEmpty)).reverse
  let origin := if base.endsWith "/v1" then String.ofList (base.toList.take (base.length - 3)) else base
  (base, origin)

/-- A character Google uses in an OAuth `code` or colab-api in a `state`, kept
    percent-encoded exactly as the address bar shows it. -/
private def oauthParamChar (c : Char) : Bool :=
  c.isAlphanum || c == '%' || c == '-' || c == '_' || c == '.' || c == '~' || c == '/'

/-- `code` and `state` from the address the browser was redirected to after
    consent (`http://127.0.0.1:8790/auth/callback?state=…&code=…&scope=…`),
    which fails to load on the operator's own computer. Anything else is refused. -/
def callbackParams? (pasted : String) : Option (String × String) :=
  let url := pasted.trimAscii.toString
  match url.splitOn "?" with
  | [_, query] =>
    let pairs := (((query.splitOn "#").headD "").splitOn "&").filterMap fun kv =>
      match kv.splitOn "=" with
      | [k, v] => some (k, v)
      | _ => none
    let get (k : String) := (pairs.find? (·.1 == k)).map Prod.snd
    match get "code", get "state" with
    | some code, some state =>
      if !code.isEmpty && code.length ≤ 2048 && code.toList.all oauthParamChar &&
          !state.isEmpty && state.length ≤ 128 && state.toList.all oauthParamChar
      then some (code, state) else none
    | _, _ => none
  | _ => none

/-- Runtimes, live runtimes and estimated cents per account email, from Core's
    rows `(provider_id, spent_cents, phase_code)`. Rows without an account part
    are skipped. -/
def usageByAccount (rows : Array (String × Nat × Nat)) : Array (String × Nat × Nat × Nat) :=
  rows.foldl (fun acc (providerId, cents, phase) =>
    match providerId.splitOn "~" with
    | [_, email] =>
      if email.isEmpty then acc
      else
        let live := if phase ≤ 1 then 1 else 0
        if acc.any (·.1 == email) then
          acc.map fun (e, n, l, c) => if e == email then (e, n + 1, l + live, c + cents) else (e, n, l, c)
        else acc.push (email, 1, live, cents)
    | _ => acc) #[]

/-- The subscription tier colab-api reported for `email` in its last accelerator listing. -/
def tierOf? (accelerators : Option JVal) (email : String) : Option String :=
  accelerators.bind fun body =>
    ((body.fieldArr? "accounts").getD #[]).findSome? fun a =>
      if a.fieldStr? "account" == some email then a.fieldStr? "tier" else none

/-- One account row for clients. `disabled` is absent from colab-api builds that
    cannot disable accounts; `controls` says whether order and disable apply. -/
def accountView (account : JVal) (priority : Nat) (accelerators : Option JVal)
    (usage : Array (String × Nat × Nat × Nat)) : JVal :=
  let email := (account.fieldStr? "email").getD ""
  let (runtimes, live, cents) := ((usage.find? (·.1 == email)).map (fun (_, n, l, c) => (n, l, c))).getD (0, 0, 0)
  .obj #[
    ("email", .str email),
    ("priority", .nat priority),
    ("usable", .bool ((account.fieldBool? "usable").getD false)),
    ("needs_login", .bool ((account.fieldBool? "needs_login").getD false)),
    ("disabled", .bool ((account.fieldBool? "disabled").getD false)),
    ("cooldown_secs", .nat ((account.fieldNat? "cooldown_secs").getD 0)),
    ("last_error", .str (((account.fieldStr? "last_error").getD "").take 300).toString),
    ("tier", match tierOf? accelerators email with | some t => .str t | none => .null),
    ("usage", .obj #[("runtimes_30d", .nat runtimes), ("live", .nat live), ("estimated_cents_30d", .nat cents)])
  ]

def accountsView (accounts : JVal) (accelerators : Option JVal) (usage : Array (String × Nat × Nat × Nat)) : JVal :=
  let items := (accounts.fieldArr? "accounts").getD #[]
  let controls := items.any (fun a => (a.field? "disabled").isSome)
  .obj #[
    ("accounts", .arr ((List.range items.size).toArray.map fun i => accountView items[i]! (i + 1) accelerators usage)),
    ("supports_order", .bool controls),
    ("supports_disable", .bool controls)
  ]

/-- Emails in a client's requested order: every pool account exactly once. -/
def validOrder (current requested : Array String) : Bool :=
  requested.size == current.size && current.all requested.contains &&
    requested.all current.contains

private def loadUsage (mc : ManagedComputeStore) (sinceSec : UInt64) : IO (Array (String × Nat × Nat × Nat)) := do
  let .ok rows ← execParamQuery mc.db
      "SELECT provider_id, spent_cents, phase_code FROM managed_machines WHERE provider='colab' AND created_at_sec>=?1;"
      #[s!"{sinceSec}"]
    | return #[]
  return usageByAccount ((rows.extract 1 rows.size).map fun r =>
    (cell r 0, (cell r 1).toNat?.getD 0, (cell r 2).toNat?.getD 9))

/-- After a pool change, availability must be read again, but the last
    accelerator listing still says each account's tier: mark the cache stale
    (stamp 0) instead of emptying it. -/
def staleKeepingTiers (entry : Option (Nat × JVal × Option JVal × Option JVal)) :
    Option (Nat × JVal × Option JVal × Option JVal) :=
  entry.map fun (_, accounts, notebooks, accelerators) => (0, accounts, notebooks, accelerators)

/-- Admin-only routes under `/api/managed-machines/providers/colab/accounts`. -/
def handle? (mc : ManagedComputeStore) (dataRoot method : String) (rest : List String)
    (body : JVal) (nowSec : UInt64) (cache : ColabAvailabilityCache := colabAvailabilityCache) :
    IO (Option (Nat × JVal)) := do
  let err (status : Nat) (code : String) : Option (Nat × JVal) := some (status, .obj #[("error", .str code)])
  let .ok key ← openProviderSecret dataRoot "colab" false true | return err 409 "colab_api_not_configured"
  let some entry := declaration? "colab" | return err 500 "colab_provider_missing"
  let (base, origin) := colabApiBases ((← IO.getEnv entry.apiBaseEnv).getD entry.defaultApiBase)
  let api := httpTransport base key
  let post (path : String) (payload : JVal) : IO (Result JVal) :=
    call api { method := "POST", path, body := some payload, timeoutMs := 30000 }
  let listing : IO (Option (Nat × JVal)) := do
    match ← call api { method := "GET", path := "/accounts" } with
    | .error e => return err (if e.status == 401 then 502 else 503) "colab_api_unavailable"
    | .ok accounts =>
      let accelerators := (← cache.get).bind (·.2.2.2)
      return some (200, accountsView accounts accelerators (← loadUsage mc (nowSec - 30 * 86400)))
  let emailArg := ((body.fieldStr? "email").getD "").trimAscii.toString
  match method, rest with
  | "GET", [] => listing
  | "POST", ["login"] =>
    match ← post "/accounts/login" (.obj #[("email", .str emailArg)]) with
    | .error _ => return err 503 "colab_api_unavailable"
    | .ok reply =>
      let some url := ((reply.fieldArr? "logins").bind (·[0]?)).bind (·.fieldStr? "url")
        | return err 502 "colab_login_unavailable"
      return some (200, .obj #[("url", .str url),
        ("instructions", .str "Sign in with the Google account in the window that opened. The page it lands on (127.0.0.1:8790) does not load: copy its full address and paste it here.")])
  | "POST", ["callback"] =>
    let some (code, state) := callbackParams? ((body.fieldStr? "url").getD "")
      | return err 400 "colab_callback_url_invalid"
    -- The callback answers in plain text, so a 200 arrives as a JSON parse error.
    match ← httpTransport origin key { method := "GET", path := s!"/auth/callback?code={code}&state={state}", timeoutMs := 30000 } with
    | .ok (status, _) => if status ≥ 300 then return err 400 "colab_login_rejected"
    | .error e => if e.status != 200 then return err (if e.status == 0 then 503 else 400) "colab_login_rejected"
    cache.modify staleKeepingTiers
    listing
  | "POST", [action] =>
    if emailArg.isEmpty && action != "order" then return err 400 "email_required"
    let payload? : Except String JVal ← match action with
      | "reset" | "remove" => pure (.ok (.obj #[("email", .str emailArg)]))
      | "disable" => pure (.ok (.obj #[("email", .str emailArg), ("disabled", .bool ((body.fieldBool? "disabled").getD true))]))
      | "order" => do
        let requested := ((body.fieldArr? "emails").getD #[]).filterMap JVal.asStr?
        match ← call api { method := "GET", path := "/accounts" } with
        | .error _ => pure (.error "colab_api_unavailable")
        | .ok current =>
          let emails := ((current.fieldArr? "accounts").getD #[]).filterMap (·.fieldStr? "email")
          pure (if validOrder emails requested then .ok (.obj #[("emails", .arr (requested.map .str))])
            else .error "colab_order_invalid")
      | _ => pure (.error "not_found")
    let payload ← match payload? with
      | .ok value => pure value
      | .error code => return err (if code == "not_found" then 404 else if code == "colab_order_invalid" then 400 else 503) code
    match ← post s!"/accounts/{action}" payload with
    | .error e =>
      -- A colab-api older than the disable/order routes answers 404 there.
      return err (if e.status == 404 then 501 else 503)
        (if e.status == 404 then "colab_api_update_required" else "colab_api_unavailable")
    | .ok _ =>
      cache.modify staleKeepingTiers
      listing
  | _, _ => return err 404 "not_found"

end OrbCore.ManagedColabAccounts
