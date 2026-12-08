/-
  Google Colab managed provider, through the `colab-api` service on the Core host
  (`http://127.0.0.1:8790/v1`) and each runtime's worker over its tunnel.
  Wire contract read from `Th0rgal/colab-api` (`ColabApi/Server.lean`,
  `worker/colab_worker.py`): the control API speaks GET and POST only; a notebook
  is created by name (idempotent on the name), read by ID for its worker URL and
  per-runtime token, and deleted with `POST /notebooks/:id/delete`. The worker
  runs `bash -lc` in `/content` and accepts file uploads only below `/content`,
  so files elsewhere are written through `exec`.
  No snapshots, no stop/resume, and no provider-side lease: Core enforces the TTL.
-/
import Std.Sync.Mutex
import OrbCore.ManagedProvider
import OrbBin.PosixExt

namespace OrbCore.ManagedProvider

open OrbBin.Json OrbBin.HttpClient

structure ColabProfile where
  size : Size
  /-- Accelerators to request, best first. -/
  accelerators : Array String

/-- Shadow prices are half the Vast.ai rate for the same accelerator class. -/
def colabProfiles : Array ColabProfile := #[
  { size := { name := "colab-auto", cpu := 8, ramGb := 30, diskGb := 100, milliCentsPerHour := 22500 },
    accelerators := #["H100", "A100", "L4", "T4"] },
  -- Measured on a fresh T4 runtime (2026-11-13, dev): 113 GB root, all free, Tesla T4.
  { size := { name := "t4", cpu := 2, ramGb := 12, diskGb := 113, milliCentsPerHour := 10000 }, accelerators := #["T4"] },
  { size := { name := "l4", cpu := 8, ramGb := 30, diskGb := 100, milliCentsPerHour := 22500 }, accelerators := #["L4"] },
  { size := { name := "a100", cpu := 12, ramGb := 80, diskGb := 150, milliCentsPerHour := 67500 }, accelerators := #["A100"] },
  { size := { name := "h100", cpu := 12, ramGb := 80, diskGb := 150, milliCentsPerHour := 120000 }, accelerators := #["H100"] },
  { size := { name := "v5e1", cpu := 8, ramGb := 32, diskGb := 100, milliCentsPerHour := 47500 }, accelerators := #["V5E1"] },
  { size := { name := "v6e1", cpu := 8, ramGb := 32, diskGb := 100, milliCentsPerHour := 67500 }, accelerators := #["V6E1"] }
]

def colabProfile? (size : String) : Option ColabProfile :=
  colabProfiles.find? (·.size.name == size)

def colabQuoteCents (size : String) (ttlMinutes : UInt64) : Result UInt64 := do
  if ttlMinutes < 5 || ttlMinutes > 720 then throw { code := "provider_invalid_ttl" }
  let some profile := colabProfile? size | throw { code := "provider_invalid_size" }
  return (profile.size.milliCentsPerHour * ttlMinutes + 59999) / 60000

/-- `colab-api` accepts only this shape for a notebook name. -/
def colabValidName (name : String) : Bool :=
  !name.isEmpty && name.length ≤ 64 && name.toList.all (fun c => c.isAlphanum || c == '_' || c == '-')

/-- Seconds the service may spend on each requested accelerator. The service
    tries candidates in turn before it answers, so the per-candidate wait is
    divided to keep the whole create call near seven minutes, inside the
    readiness deadline that started before it. -/
def colabAssignTimeoutSecs (candidates : Nat) : Nat := max 60 (min 180 (420 / max 1 candidates))

/-- Total seconds `colab-api` may spend rotating across accounts and candidate
    accelerators before returning a clean error, leaving headroom for worker
    startup and tunnel health checks inside Core's HTTP read timeout.
    The service splits this budget across every usable account times every
    candidate, so it does not shrink with the candidate count: at 210 s a
    one-accelerator size gave each of three accounts about 70 s, shorter than
    a busy T4 assignment, and every account timed out (colab-api log,
    26 Nov to 1 Dec 2026: `DEADLINE_EXCEEDED after 69s / 68s / 66s`). -/
def colabTotalTimeoutSecs (_candidates : Nat) : Nat := 420

def colabSpawnBody (spec : SpawnSpec) : Result JVal := do
  let some profile := colabProfile? spec.size | throw { code := "provider_invalid_size" }
  if !colabValidName spec.name then throw { code := "provider_invalid_name" }
  -- A runtime has no saved images; a restore request must not silently start fresh.
  if !(#["", "orb-node-base", "provider-default"].contains spec.fromSnapshot) then
    throw { code := "provider_snapshots_unsupported" }
  return .obj #[("name", .str spec.name), ("accelerator", .arr (profile.accelerators.map .str)),
    ("assign_timeout_secs", .nat (colabAssignTimeoutSecs profile.accelerators.size)),
    ("total_timeout_secs", .nat (colabTotalTimeoutSecs profile.accelerators.size)),
    ("worker", .bool true)]

/-- A typed error for a refused `POST /notebooks`, from the service's status
    and `error` text. The text itself never leaves Core (it names the pool's
    accounts); only these codes do, so a caller can tell "no account can rent
    now" from "Google had no runtime in time" from an unknown failure, where it
    used to see `provider_http_error` for all three.
    - `no usable Colab account` is thrown before any account is tried, so
      nothing was created: a definitive refusal (422) that releases the
      reservation at once.
    - `every account failed` is a 503 after attempts the service cancels on its
      deadline; cancellation is best effort, so it stays uncertain (503). -/
def colabSpawnError (status : Nat) (body : JVal) : ProviderError :=
  let text := (body.fieldStr? "error").getD ""
  let has (needle : String) := (text.splitOn needle).length > 1
  if status == 503 && text.startsWith "no usable Colab account" then
    { status := 422, code := "colab_no_usable_account" }
  else if status == 503 && text.startsWith "every account failed" then
    if has "QUOTA_EXCEEDED" || has "TOO_MANY_ACTIVE_RUNTIMES" then { status, code := "colab_accounts_out_of_quota" }
    else if has "DEADLINE_EXCEEDED" || has "RESOURCE_EXHAUSTED" || has "out of stock" then
      { status, code := "colab_no_runtime_available" }
    else if has "not eligible" then { status, code := "colab_accelerator_ineligible" }
    else { status, code := "colab_all_accounts_failed" }
  else { status, code := "provider_http_error" }

private def notebookPath (id : String) : String := "/notebooks/" ++ urlEncodeComponent id

/-- A runtime accepts guest commands once its worker tunnel is published. The
    list has no tunnel URL and reports `connected` instead; a notebook record can
    be connected before its tunnel exists, so there only the URL counts. -/
private def colabMachine (item : JVal) (fromList : Bool := false) : Result Machine := do
  let id := (item.fieldStr? "id").getD ""
  if id.trimAscii.toString.isEmpty then throw { code := "provider_missing_machine_id" }
  let reachable := if fromList then item.fieldBool? "connected" == some true
    else ((item.fieldStr? "worker_url").filter (!·.isEmpty)).isSome
  return { providerId := id, name := (item.fieldStr? "name").getD "", state := if reachable then "running" else "provisioning" }

/-- The worker's address and per-runtime token come only from the notebook
    record. Anything but an HTTPS URL without whitespace is refused. -/
private def colabWorker (api : Transport) (id : String) : IO (Result (String × String)) := do
  match ← call api { method := "GET", path := notebookPath id } with
  | .error e => return .error e
  | .ok body =>
    let url := (body.fieldStr? "worker_url").getD ""
    let token := (body.fieldStr? "worker_token").getD ""
    if !url.startsWith "https://" || url.any (fun c => c.isWhitespace) || token.isEmpty then
      return .error { status := 502, code := "provider_worker_unavailable" }
    return .ok (String.ofList (url.toList.reverse.dropWhile (· == '/')).reverse, token)

private def shellQuote (s : String) : String := "'" ++ String.intercalate "'\\''" (s.splitOn "'") ++ "'"

/-- Google's `/v1beta/runtimespecs` marks paid GPUs/TPUs (`A100`, `L4`, `V5E1`, `V6E1`)
    `eligible: true` even when `/v1beta/subscription` reports `SUBSCRIPTION_TIER_FREE`
    with zero paid compute units, where `POST /v1beta/runtimes` hangs until
    `DEADLINE_EXCEEDED` and puts the pool on cooldown. When `colab-api` includes
    live `ccu-info` (`ccu`), its `eligible_gpus` / `eligible_tpus` / `ineligible_gpus`
    and `ccu_milli` balance distinguish Pay-As-You-Go accounts (`SUBSCRIPTION_TIER_FREE`
    with paid compute units) from unpaid free accounts. -/
def colabAccountAllowsAccelerator (account : JVal) (accelerator : String) : Bool :=
  let up := accelerator.toUpper
  if up == "NONE" then true
  else match account.field? "ccu" with
    | some ccu =>
      let strs (k : String) := ((ccu.fieldArr? k).getD #[]).filterMap JVal.asStr?
      let gpus := strs "eligible_gpus"
      let tpus := strs "eligible_tpus"
      let denied := strs "ineligible_gpus"
      let ccuMilli := (ccu.fieldNat? "ccu_milli").getD 0
      if denied.any (·.toUpper == up) then false
      else if account.fieldStr? "tier" == some "SUBSCRIPTION_TIER_FREE" && ccuMilli == 0 then
        up == "T4"
      else if !gpus.isEmpty || !tpus.isEmpty then
        (gpus ++ tpus).any (·.toUpper == up)
      else true
    | none =>
      match account.fieldStr? "tier" with
      | some "SUBSCRIPTION_TIER_FREE" => up == "T4"
      | _ => true

def colabTierAllowsAccelerator (tier? : Option String) (accelerator : String) : Bool :=
  colabAccountAllowsAccelerator
    (.obj (match tier? with | some t => #[("tier", .str t)] | none => #[])) accelerator

/-- Accounts, running notebooks and eligible accelerators decide availability.
    A failed accelerator listing is tolerated, as the service omits accounts it
    cannot query; a failed account listing is not. -/
def colabAvailabilityOf (spec : SpawnSpec) (accounts : JVal) (notebooks accelerators : Option JVal) : Availability :=
  match accounts.fieldArr? "accounts" with
  | none => { status := .unknown, reason := "accounts_incomplete" }
  | some all =>
    let unusableEmails := (all.filter (·.fieldBool? "usable" != some true)).filterMap (·.fieldStr? "email")
    let usable := (all.filter (·.fieldBool? "usable" == some true)).size
    let listed := (notebooks.bind (·.fieldArr? "notebooks")).map (·.size)
    let eligible := accelerators.map fun body =>
      ((body.fieldArr? "accounts").getD #[]).foldl (fun acc account =>
        let acctEmail := (account.fieldStr? "account").getD ""
        if !acctEmail.isEmpty && unusableEmails.contains acctEmail then acc
        else
          acc ++ ((((account.fieldArr? "available").getD #[]).filter (·.fieldBool? "eligible" == some true)).filterMap
            (·.fieldStr? "accelerator")).filter (colabAccountAllowsAccelerator account)) (#[] : Array String)
    if usable == 0 then { status := .saturated, reason := "no_usable_account" }
    else if listed.any (· ≥ usable) then { status := .saturated, reason := "all_accounts_busy" }
    else match eligible with
      | some names =>
        if names.isEmpty then { status := .saturated, reason := "no_eligible_accelerator" }
        else match colabProfile? spec.size with
          | some profile =>
            if !profile.accelerators.any names.contains then { status := .saturated, reason := "accelerator_ineligible" }
            else if usable < all.size then { status := .degraded, reason := "some_accounts_unusable" }
            else if !(#["H100", "A100", "L4", "V6E1", "V5E1"].any names.contains) then { status := .degraded, reason := "only_t4_eligible" }
            else { status := .available }
          | none =>
            if usable < all.size then { status := .degraded, reason := "some_accounts_unusable" } else { status := .available }
      | none =>
        if usable < all.size then { status := .degraded, reason := "some_accounts_unusable" }
        else { status := .available, reason := "accelerators_not_observed" }

abbrev ColabAvailabilityCache := IO.Ref (Option (Nat × JVal × Option JVal × Option JVal))

initialize colabAvailabilityCache : ColabAvailabilityCache ← IO.mkRef none

/-- Fetch `/accounts` and, in parallel, `/notebooks` + `/accelerators` from `colab-api`,
    updating `cache`. Retains prior `accelerators` when `/accelerators` fails transiently
    so last-known tiers and CCU quota are never erased by a blip. -/
def fetchColabSnapshot (api : Transport) (cache : ColabAvailabilityCache)
    (nowMs : IO Nat := IO.monoMsNow) : IO (Result (JVal × Option JVal × Option JVal)) := do
  let prevAccels := (← cache.get).bind (·.2.2.2)
  match ← call api { method := "GET", path := "/accounts" } with
  | .error e => return .error e
  | .ok accounts =>
    let items := (accounts.fieldArr? "accounts").getD #[]
    let anyUsable := items.any (·.fieldBool? "usable" == some true)
    let nbTask ← IO.asTask (call api { method := "GET", path := "/notebooks" })
    let accelTask? ← if anyUsable then
        some <$> IO.asTask (call api { method := "GET", path := "/accelerators", timeoutMs := 60000 })
      else pure none
    let notebooks := (← IO.ofExcept nbTask.get).toOption
    let accelerators ← match accelTask? with
      | none => pure prevAccels
      | some t =>
        match ← IO.ofExcept t.get with
        | .ok fresh => pure (some fresh)
        | .error _ => pure prevAccels
    let stamp ← nowMs
    cache.set (some (stamp, accounts, notebooks, accelerators))
    return .ok (accounts, notebooks, accelerators)

structure ColabPoolSwrState where
  generation : Nat := 0
  inFlight?  : Option (Nat × Task (Except IO.Error (Result (JVal × Option JVal × Option JVal)))) := none
  deriving Inhabited

/-- Singleflight SWR coordinator for `ColabAvailabilityCache` (`PROV06` pattern). -/
structure ColabPoolSwrHub where
  mu : Std.Mutex ColabPoolSwrState
  deriving Nonempty

def newColabPoolSwrHub : IO ColabPoolSwrHub := do
  return { mu := ← Std.Mutex.new {} }

initialize globalColabPoolSwrHub : ColabPoolSwrHub ← newColabPoolSwrHub

/-- Bump generation so any pre-mutation background probe cannot overwrite newer pool state. -/
def invalidateColabSwrGeneration (hub : ColabPoolSwrHub) : IO Unit :=
  hub.mu.atomically do
    modify fun st => { st with generation := st.generation + 1, inFlight? := none }

/-- Join an existing in-flight Colab refresh at the current generation, or start one dedicated task. -/
def ensureColabRefreshTask (hub : ColabPoolSwrHub) (cache : ColabAvailabilityCache)
    (api : Transport) (nowMs : IO Nat := IO.monoMsNow) :
    IO (Task (Except IO.Error (Result (JVal × Option JVal × Option JVal)))) :=
  hub.mu.atomically do
    let st ← get
    let gen := st.generation
    if let some (runningGen, existing) := st.inFlight? then
      if runningGen == gen then
        return existing
    let prevEntry ← cache.get
    let task ← IO.asTask (prio := .dedicated) do
      let res ← do
        match ← call api { method := "GET", path := "/accounts" } with
        | .error e => pure (.error e)
        | .ok accounts =>
          let items := (accounts.fieldArr? "accounts").getD #[]
          let anyUsable := items.any (·.fieldBool? "usable" == some true)
          let nbTask ← IO.asTask (call api { method := "GET", path := "/notebooks" })
          let accelTask? ← if anyUsable then
              some <$> IO.asTask (call api { method := "GET", path := "/accelerators", timeoutMs := 60000 })
            else pure none
          let notebooks := (← IO.ofExcept nbTask.get).toOption
          let prevAccels := prevEntry.bind (·.2.2.2)
          let accelerators ← match accelTask? with
            | none => pure prevAccels
            | some t =>
              match ← IO.ofExcept t.get with
              | .ok fresh => pure (some fresh)
              | .error _ => pure prevAccels
          pure (.ok (accounts, notebooks, accelerators))
      let stamp := max 1 (← nowMs)
      hub.mu.atomically do
        let cur ← get
        let nextInFlight := match cur.inFlight? with
          | some (g, _) => if g == gen then none else cur.inFlight?
          | none => none
        set { cur with inFlight? := nextInFlight }
        if cur.generation == gen then
          if let .ok (accounts, notebooks, accelerators) := res then
            cache.set (some (stamp, accounts, notebooks, accelerators))
      return res
    set { st with inFlight? := some (gen, task) }
    return task

/-- Return last-known Colab `(accounts, notebooks, accelerators)` immediately when warm,
    refreshing stale (`≥ freshTtlMs` or stamp `0`) or incomplete entries via deduplicated
    background `IO.asTask`. Cold misses join the singleflight refresh task. -/
def readColabSnapshotSwr (hub : ColabPoolSwrHub) (cache : ColabAvailabilityCache)
    (api : Transport) (freshTtlMs : Nat := 60000) (nowMs : IO Nat := IO.monoMsNow) :
    IO (Result (JVal × Option JVal × Option JVal)) := do
  let now ← nowMs
  match ← cache.get with
  | some (stamp, accounts, notebooks, accelerators) =>
    if accounts != .null then
      let usableMissingAccels :=
        accelerators.isNone &&
        ((accounts.fieldArr? "accounts").getD #[]).any (·.fieldBool? "usable" == some true)
      if stamp == 0 || now ≥ stamp + freshTtlMs || usableMissingAccels then
        discard <| ensureColabRefreshTask hub cache api nowMs
      return .ok (accounts, notebooks, accelerators)
    let task ← ensureColabRefreshTask hub cache api nowMs
    match ← IO.wait task with
    | .ok res => return res
    | .error _ => return .error { status := 503, code := "colab_api_unavailable" }
  | none =>
    let task ← ensureColabRefreshTask hub cache api nowMs
    match ← IO.wait task with
    | .ok res => return res
    | .error _ => return .error { status := 503, code := "colab_api_unavailable" }

private def unsupportedColab {α : Type} : IO (Result α) :=
  pure (.error { code := "provider_operation_unsupported" })

/-- `worker` builds the transport for one runtime from its URL and token. -/
def colab (api : Transport)
    (worker : String → String → Transport := fun url token => httpTransport url token)
    (cache : ColabAvailabilityCache := colabAvailabilityCache) (nowMs : IO Nat := IO.monoMsNow)
    (sleep : UInt32 → IO Unit := fun ms => do IO.sleep ms) : Provider :=
  let ensureWorkerReady (url token : String) : IO (Result Unit) := do
    let req : Request := { method := "GET", path := "/health", timeoutMs := 10000 }
    let mut lastErr : ProviderError := { code := "provider_worker_unavailable" }
    for attempt in [0:5] do
      match ← call (worker url token) req with
      | .ok _ => return .ok ()
      | .error e =>
        lastErr := e
        if !(e.status == 0 || #[502, 503, 530].contains e.status) || attempt == 4 then
          return .error e
        sleep 2000
    return .error lastErr
  let execOnce (id script : String) (timeout : UInt32) : IO (Result JVal) := do
    match ← colabWorker api id with
    | .error e => return .error e
    | .ok (url, token) =>
      match ← ensureWorkerReady url token with
      | .error e => return .error e
      | .ok () =>
        let request : Request := {
          method := "POST"
          path := "/exec"
          body := some (.obj #[("cmd", .str script), ("timeout", .nat timeout.toNat)])
          timeoutMs := timeout * 1000 + 30000
        }
        match ← call (worker url token) request with
        | .error e => return .error e
        | .ok reply =>
          -- A timed-out command has no exit code: that is a failure, never success.
          if (reply.fieldInt? "exit_code").isNone || reply.fieldBool? "timed_out" == some true then
            return .error { code := "provider_exec_failed" }
          return .ok reply
  -- A quick tunnel drops requests for a moment now and then. Those answers come
  -- from the tunnel edge or from a record without a tunnel yet, before the
  -- worker ran anything, so one retry after re-reading the record is safe. A
  -- lost connection (no status) is not retried: the command may have run.
  let execOn (id script : String) (timeoutSecs : UInt32) : IO (Result JVal) := do
    let timeout := max 1 (min timeoutSecs 600)
    match ← execOnce id script timeout with
    | .ok reply => return .ok reply
    | .error e =>
      if !(#[502, 503, 530].contains e.status) then return .error e
      sleep 2000
      execOnce id script timeout
  {
    name := "colab"
    readinessDeadlineSecs := 900
    isReady := fun s => s == "running"
    isStopped := fun s => #["stopped", "deleted", "error", "failed", "offline"].contains s
    quoteCents := colabQuoteCents
    availability := fun spec => do
      let now ← nowMs
      let (accounts, notebooks, accelerators) ← match ← cache.get with
        | some (stamp, a, n, x) => if now < stamp + 30000 then pure (a, n, x) else pure (JVal.null, none, none)
        | none => pure (JVal.null, none, none)
      if accounts != .null then return .ok (colabAvailabilityOf spec accounts notebooks accelerators)
      match ← fetchColabSnapshot api cache nowMs with
      | .error e => return .error e
      | .ok (accounts, notebooks, accelerators) =>
        return .ok (colabAvailabilityOf spec accounts notebooks accelerators)
    spawn := fun spec => do
      if spec.idempotencyKey.isEmpty then return .error { code := "provider_idempotency_key_required" }
      match colabSpawnBody spec with
      | .error e => return .error e
      | .ok body =>
        -- The service tries accounts and accelerators within `total_timeout_secs`,
        -- then waits up to 60 s for the worker tunnel to pass `/health`.
        let candidates := ((colabProfile? spec.size).map (·.accelerators.size)).getD 1
        let request : Request := {
          method := "POST"
          path := "/notebooks"
          body := some body
          timeoutMs := ((colabTotalTimeoutSecs candidates + 120) * 1000).toUInt32
        }
        cache.set none
        match ← api request with
        | .error e => return .error e
        | .ok (status, reply) =>
          if 200 ≤ status && status < 300 then return colabMachine reply
          return .error (colabSpawnError status reply)
    get := fun id => do
      match ← call api { method := "GET", path := notebookPath id } with
      | .error e => return .error e
      | .ok body => return colabMachine body
    list := do
      match ← call api { method := "GET", path := "/notebooks" } with
      | .error e => return .error e
      | .ok body =>
        let some items := body.fieldArr? "notebooks" | return .error { code := "provider_invalid_machine_list" }
        let mut out := #[]
        for item in items do
          match colabMachine item true with
          | .error e => return .error e
          | .ok machine => out := out.push machine
        return .ok out
    destroy := fun id => do
      cache.set none
      match ← callUnit api { method := "POST", path := notebookPath id ++ "/delete", body := some (.obj #[]), timeoutMs := 60000 } with
      | .error e => if e.status == 404 then return .ok () else return .error e
      | .ok () => return .ok ()
    stop := fun _ => unsupportedColab
    resume := fun _ _ => unsupportedColab
    fork := fun _ _ => unsupportedColab
    -- A runtime has no lease at the provider; Core's own TTL is the only one.
    extend := fun _ _ => pure (.ok ())
    saveSnapshot := fun _ _ => unsupportedColab
    getSnapshot := fun _ => unsupportedColab
    listSnapshots := pure (.ok #[])
    deleteSnapshot := fun _ => unsupportedColab
    -- The worker's upload route cannot leave `/content`, so write through exec:
    -- decode beside the target, restrict the mode, then rename into place.
    writeFile := fun id path content => do
      if !path.startsWith "/" || path.contains '\n' then return .error { code := "provider_invalid_path" }
      let target := shellQuote path
      let script := "set -e; umask 077; mkdir -p \"$(dirname " ++ target ++ ")\"; printf %s " ++
        shellQuote (OrbBin.PosixExt.base64Encode content.toUTF8) ++ " | base64 -d > " ++ target ++ ".tmp; chmod 600 " ++
        target ++ ".tmp; mv -f " ++ target ++ ".tmp " ++ target
      return (← execOn id script 60).map (fun _ => ())
    -- The worker runs as root; `sudo` in the shared bootstrap command is a shim
    -- when the runtime image does not ship it.
    exec := fun id command timeoutSecs =>
      execOn id (sudoShim ++ command) timeoutSecs
  }

def colabDeclaration : Declaration := {
  name := "colab"
  displayName := "Google Colab"
  secretName := "COLAB_API_TOKEN"
  apiBaseEnv := "COLAB_API_URL"
  defaultApiBase := "http://127.0.0.1:8790/v1"
  sizes := colabProfiles.map (·.size)
  readinessDeadlineSecs := 900
  bootstrapMode := .execSupervised
  supportsStopResume := false
  supportsSnapshots := false
  supportsExtend := true
  quoteCents := colabQuoteCents
  create := fun transport => colab transport
  -- A notebook ID is `<runtime>~<Google account email>`. The pool's accounts
  -- are the operator's; a user who rents a runtime sees only the runtime part.
  publicId := fun id => (id.splitOn "~").headD id
}

end OrbCore.ManagedProvider
