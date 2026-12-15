import OrbCore.ManagedProviderRegistry

namespace OrbCore.ManagedProviderColabTests

open OrbCore.ManagedProvider OrbBin.Json

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"Colab provider contract: {label}")

private def accountsBody (usable total : Nat) : JVal := .obj #[("accounts", .arr
  ((Array.range total).map fun i => .obj #[("email", .str s!"a{i}@example.com"), ("usable", .bool (decide (i < usable)))]))]

private def acceleratorsBody (eligible : Array String) : JVal := .obj #[("accounts", .arr #[.obj #[
  ("account", .str "a0@example.com"),
  ("available", .arr (eligible.map fun name => .obj #[("accelerator", .str name), ("eligible", .bool true)]))]])]

/-- Mock control API and worker that behave like `colab-api`: GET and POST only,
    401 before routing, name validation, 404 for a gone runtime, 502 before the
    tunnel is published, and a worker that requires the per-runtime token. -/
def run : IO Unit := do
  let apiRequests ← IO.mkRef (#[] : Array Request)
  let workerRequests ← IO.mkRef (#[] : Array (String × String × Request))
  let accounts ← IO.mkRef (accountsBody 2 2)
  let notebooks ← IO.mkRef (#[] : Array JVal)
  let eligible ← IO.mkRef #["T4", "L4"]
  let tunnelUp ← IO.mkRef true
  let partialWorker ← IO.mkRef (none : Option (JVal × JVal))
  let workerBlips ← IO.mkRef (0 : Nat)
  let healthBlips ← IO.mkRef (0 : Nat)
  let sleeps ← IO.mkRef (#[] : Array UInt32)
  let clock ← IO.mkRef (0 : Nat)
  let cache ← IO.mkRef none
  let notebookId := "rt-1~a0@example.com"
  let api : Transport := fun req => do
    apiRequests.modify (·.push req)
    if req.method != "GET" && req.method != "POST" then return .ok (400, .obj #[("error", .str "bad request")])
    let body := req.body.getD .null
    if req.method == "GET" && req.path == "/accounts" then return .ok (200, ← accounts.get)
    if req.method == "GET" && req.path == "/accelerators" then return .ok (200, acceleratorsBody (← eligible.get))
    if req.method == "GET" && req.path == "/notebooks" then return .ok (200, .obj #[("notebooks", .arr (← notebooks.get))])
    if req.method == "POST" && req.path == "/notebooks" then
      let name := (body.fieldStr? "name").getD ""
      if !colabValidName name || (body.fieldArr? "accelerator").isNone then
        return .ok (400, .obj #[("error", .str "bad notebook name")])
      let item := JVal.obj #[("id", .str notebookId), ("name", .str name), ("accelerator", .str "T4"),
        ("worker_url", .null), ("job_errors", .arr #[])]
      notebooks.set #[.obj #[("id", .str notebookId), ("name", .str name), ("connected", .bool false)]]
      return .ok (201, item)
    -- The ID contains `~` and `@`; an unencoded path would not match.
    if req.path == "/notebooks/rt-1~a0%40example.com" && req.method == "GET" then
      if (← notebooks.get).isEmpty then return .ok (404, .obj #[("error", .str "HTTP 404")])
      if !(← tunnelUp.get) then return .ok (502, .obj #[("error", .str "no connection info")])
      -- The record can exist and be connected before its tunnel is published.
      if let some (url, token) ← partialWorker.get then
        return .ok (200, .obj #[("id", .str notebookId), ("connected", .bool true), ("worker_url", url), ("worker_token", token)])
      return .ok (200, .obj #[("id", .str notebookId), ("name", .str "orb-managed-dev-t"),
        ("worker_url", .str "https://unit-test.trycloudflare.com/"), ("worker_token", .str "per-runtime-token")])
    if req.path == "/notebooks/rt-1~a0%40example.com/delete" && req.method == "POST" then
      notebooks.set #[]
      return .ok (200, .obj #[("deleted", .str notebookId)])
    return .ok (404, .obj #[("error", .str "HTTP 404")])
  let worker : String → String → Transport := fun url token req => do
    workerRequests.modify (·.push (url, token, req))
    if req.method == "GET" && req.path == "/health" then
      if (← healthBlips.get) > 0 then
        healthBlips.modify (· - 1)
        return .error { code := "provider_transport_failed_outcome_uncertain" }
      return .ok (200, .obj #[("ok", .bool true)])
    if token != "per-runtime-token" then return .ok (401, .obj #[("error", .str "unauthorized")])
    if (← workerBlips.get) > 0 then
      workerBlips.modify (· - 1)
      return .ok (530, .null)
    let body := req.body.getD .null
    if req.method == "POST" && req.path == "/exec" then
      let some cmd := body.fieldStr? "cmd" | return .ok (400, .obj #[("error", .str "missing cmd")])
      if (cmd.splitOn "sleep-forever").length > 1 then
        return .ok (200, .obj #[("exit_code", .null), ("timed_out", .bool true), ("output", .str "")])
      return .ok (200, .obj #[("exit_code", .nat 0), ("timed_out", .bool false), ("output", .str "")])
    return .ok (404, .null)
  let provider := colab api worker cache clock.get (fun ms => sleeps.modify (·.push ms))

  let some entry := declaration? "colab" | throw (IO.userError "colab missing from registry")
  check (entry.secretName == "COLAB_API_TOKEN" && entry.defaultApiBase == "http://127.0.0.1:8790/v1" &&
    entry.bootstrapMode == .execSupervised && !entry.supportsSnapshots && !entry.supportsStopResume &&
    entry.sizes.map (·.name) == #["colab-auto", "t4", "l4", "a100", "h100", "v5e1", "v6e1"]) "declaration"
  check ((quote "colab" "t4" 60).toOption == some 10 && (quote "colab" "l4" 60).toOption == some 23 &&
    (quote "colab" "a100" 60).toOption == some 68 && (quote "colab" "h100" 60).toOption == some 120 &&
    (quote "colab" "v5e1" 60).toOption == some 48 && (quote "colab" "colab-auto" 720).toOption == some 270 &&
    !(quote "colab" "small" 60).isOk && !(quote "colab" "t4" 721).isOk) "shadow prices at half the Vast.ai rate"

  check (publicProviderId "colab" notebookId == "rt-1" && publicProviderId "boat" "sb-1~x" == "sb-1~x" &&
    publicProviderId "leanci" "11111111-2222-3333-4444-555555555555" == "11111111-2222-3333-4444-555555555555")
    "the pool account's email is not part of the ID shown to a machine's owner"
  let spec : SpawnSpec := { name := "orb-managed-dev-t", size := "t4", ttlSeconds := 600, idempotencyKey := "k1" }
  let before := (← apiRequests.get).size
  check (!(← provider.spawn { spec with name := "bad name!" }).isOk && !(← provider.spawn { spec with idempotencyKey := "" }).isOk &&
    !(← provider.spawn { spec with fromSnapshot := "warm" }).isOk && !(← provider.spawn { spec with size := "small" }).isOk &&
    (← apiRequests.get).size == before) "invalid name, missing key, snapshot or unknown size refused before I/O"
  let .ok created ← provider.spawn spec | throw (IO.userError "spawn failed")
  let sent := ((← apiRequests.get).back!.body.getD .null)
  check (created.providerId == notebookId && !provider.isReady created.state &&
    (sent.fieldArr? "accelerator").map (·.size) == some 1 && sent.fieldBool? "worker" == some true &&
    sent.fieldNat? "assign_timeout_secs" == some 180 && sent.fieldNat? "total_timeout_secs" == some 420 &&
    (← apiRequests.get).back!.timeoutMs == 540000)
    "create by name with the accelerator list; no tunnel yet is not ready"
  let errBody (text : String) : JVal := .obj #[("error", .str text)]
  check (colabSpawnError 503 (errBody "no usable Colab account (all cooling down or need login): see GET /v1/accounts") ==
      { status := 422, code := "colab_no_usable_account" } &&
    colabSpawnError 503 (errBody "every account failed: [a@x: runtime creation DEADLINE_EXCEEDED after 69s (T4)]") ==
      { status := 503, code := "colab_no_runtime_available" } &&
    colabSpawnError 503 (errBody "every account failed: [a@x: create runtime: HTTP 429: QUOTA_EXCEEDED_GPU]") ==
      { status := 503, code := "colab_accounts_out_of_quota" } &&
    colabSpawnError 503 (errBody "every account failed: [a@x: boom]") == { status := 503, code := "colab_all_accounts_failed" } &&
    colabSpawnError 503 (errBody "every account failed: [a@x: accelerator H100 is not eligible on this account; eligible: [T4/STANDARD]]") ==
      { status := 503, code := "colab_accelerator_ineligible" } &&
    colabSpawnError 502 (errBody "anything") == { status := 502, code := "provider_http_error" })
    "a refused create names its cause without the pool's account text; only 'no usable account' is definitive"
  let .ok auto := colabSpawnBody { spec with size := "colab-auto" } | throw (IO.userError "auto body")
  check ((auto.fieldArr? "accelerator").map (·.filterMap JVal.asStr?) == some #["H100", "A100", "L4", "T4"]) "auto order, GPUs only"

  tunnelUp.set false
  check (!(← provider.get notebookId).isOk && !(← provider.exec notebookId "true" 30).isOk) "no tunnel yet: neither ready nor executable"
  tunnelUp.set true
  let validUrl := JVal.str "https://unit-test.trycloudflare.com/"
  let validToken := JVal.str "per-runtime-token"
  for details in #[(JVal.null, JVal.null), (validUrl, .null), (validUrl, .str ""),
      (.str "https://", validToken), (.str "http://unit-test.invalid", validToken), (.str "https://bad host", validToken)] do
    partialWorker.set (some details)
    let .ok early ← provider.get notebookId | throw (IO.userError "incomplete worker lookup failed")
    check (!provider.isReady early.state && !(← provider.exec notebookId "true" 30).isOk &&
      (← workerRequests.get).isEmpty) "incomplete worker details cannot start bootstrap or reach the worker"
  partialWorker.set none
  let .ok complete ← provider.get notebookId | throw (IO.userError "complete worker lookup failed")
  check (provider.isReady complete.state) "publishing valid worker details unblocks the same notebook"
  sleeps.set #[]
  healthBlips.set 2
  let healthBefore := (← workerRequests.get).size
  check ((← provider.exec notebookId "true" 30).isOk &&
    (← workerRequests.get).size == healthBefore + 4 && (← sleeps.get) == #[2000, 2000])
    "transient DNS/TLS failures on /health are retried before /exec runs"
  sleeps.set #[]
  workerBlips.set 1
  let blipBefore := (← workerRequests.get).size
  check ((← provider.exec notebookId "true" 30).isOk && (← workerRequests.get).size == blipBefore + 4 && (← sleeps.get) == #[2000])
    "one tunnel-edge failure is retried once"
  workerBlips.set 2
  check (!(← provider.exec notebookId "true" 30).isOk) "a second failure is not retried again"
  workerBlips.set 0
  let .ok ready ← provider.get notebookId | throw (IO.userError "get failed")
  let .ok listed ← provider.list | throw (IO.userError "list failed")
  check (provider.isReady ready.state && listed.size == 1 && !listed.any (fun m => provider.isReady m.state)) "ready follows the published tunnel"

  let .ok ran ← provider.exec notebookId "echo ok" 90 | throw (IO.userError "exec failed")
  let (url, token, execReq) := (← workerRequests.get).back!
  let execBody := execReq.body.getD .null
  check (ran.fieldInt? "exit_code" == some 0 && url == "https://unit-test.trycloudflare.com" && token == "per-runtime-token" &&
    execReq.path == "/exec" && execBody.fieldNat? "timeout" == some 90 &&
    ((execBody.fieldStr? "cmd").map (·.endsWith "echo ok")) == some true) "exec on the worker with the per-runtime token"
  check (!(← provider.exec notebookId "sleep-forever" 5).isOk) "a timed-out command is a failure"
  check ((← provider.writeFile notebookId "/home/user/.orb/enroll.env" "A='1'\n").isOk &&
    !(← provider.writeFile notebookId "relative/path" "x").isOk) "file write"
  let (_, _, fileReq) := (← workerRequests.get).back!
  let fileCmd := ((fileReq.body.getD .null).fieldStr? "cmd").getD ""
  check (fileReq.method == "POST" && fileReq.path == "/exec" && (fileCmd.splitOn "QT0nMScK").length == 2 &&
    (fileCmd.splitOn "chmod 600 '/home/user/.orb/enroll.env'.tmp").length == 2 &&
    (fileCmd.splitOn "A='1'").length == 1) "files outside /content go through exec as base64, mode 0600, never as raw text"

  check ((← provider.extend notebookId 600).isOk && !(← provider.stop notebookId).isOk &&
    !(← provider.saveSnapshot notebookId "warm").isOk && (← provider.listSnapshots).toOption == some #[])
    "no provider lease to extend; stop and snapshots are unsupported, not faked"
  check ((← provider.destroy notebookId).isOk && (← apiRequests.get).back!.method == "POST" &&
    !(← provider.get notebookId).isOk && (← provider.destroy notebookId).isOk) "delete is a POST; a gone runtime answers 404"

  -- Availability from accounts, running notebooks and eligible accelerators; 30 s cache.
  let observe (s : SpawnSpec) : IO Availability := do
    let .ok value ← provider.availability s | throw (IO.userError "availability failed")
    return value
  apiRequests.set #[]
  check ((← observe spec).status == .available && (← apiRequests.get).size == 3) "available"
  check ((← observe spec).status == .available && (← apiRequests.get).size == 3) "cached within 30 s"
  check ((← observe { spec with size := "h100" }).status == .saturated) "requested accelerator not eligible"
  check (colabAssignTimeoutSecs 1 == 180 && colabAssignTimeoutSecs 4 == 105 &&
    colabTotalTimeoutSecs 1 == 420 && colabTotalTimeoutSecs 4 == 420 &&
    colabTotalTimeoutSecs 1 + 120 < 900)
    "the whole create call fits inside the readiness deadline"
  -- colab-api gives each attempt `total / (usable accounts × candidates)`, capped
  -- by the per-candidate timeout: three accounts and one T4 get 140 s each, not 70.
  check (min (colabAssignTimeoutSecs 1) (colabTotalTimeoutSecs 1 / 3) == 140)
    "a one-accelerator size keeps a usable wait per account"
  eligible.set #["T4"]
  clock.set 31000
  check ((← observe spec).status == .degraded) "only T4 eligible degrades"
  eligible.set #["T4", "L4"]
  clock.set 62000
  check ((← observe spec).status == .available) "back to available"
  clock.set 100000
  accounts.set (accountsBody 1 2)
  check ((← observe spec).status == .degraded) "an unusable account degrades"
  clock.set 140000
  accounts.set (accountsBody 0 2)
  check ((← observe spec).status == .saturated) "no usable account"
  clock.set 180000
  accounts.set (accountsBody 1 1)
  notebooks.set #[.obj #[("id", .str "busy~a0@example.com"), ("connected", .bool true)]]
  check ((← observe spec).status == .saturated) "every usable account already runs a notebook"
  clock.set 220000
  notebooks.set #[]
  eligible.set #[]
  check ((← observe spec).status == .saturated) "no eligible accelerator"
  clock.set 260000
  accounts.set (.obj #[])
  check ((← observe spec).status == .unknown) "an uninterpretable account list is unknown"
  -- Google's `/v1beta/runtimespecs` marks paid GPUs/TPUs `eligible: true` even on `SUBSCRIPTION_TIER_FREE`;
  -- only T4/CPU are treated as assignable there, while paid tiers keep A100/L4/TPU eligibility.
  let freeAccels : JVal := .obj #[("accounts", .arr #[.obj #[
    ("account", .str "free@example.com"), ("tier", .str "SUBSCRIPTION_TIER_FREE"),
    ("available", .arr #[
      .obj #[("accelerator", .str "A100"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "V6E1"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "T4"), ("eligible", .bool true)]])]])]
  let proAccels : JVal := .obj #[("accounts", .arr #[.obj #[
    ("account", .str "pro@example.com"), ("tier", .str "SUBSCRIPTION_TIER_PRO"),
    ("available", .arr #[
      .obj #[("accelerator", .str "A100"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "T4"), ("eligible", .bool true)]])]])]
  let paygAccels : JVal := .obj #[("accounts", .arr #[.obj #[
    ("account", .str "a0@example.com"), ("tier", .str "SUBSCRIPTION_TIER_FREE"),
    ("ccu", .obj #[("ccu_milli", .nat 66842), ("eligible_gpus", .arr #[.str "A100", .str "L4", .str "T4"]),
      ("ineligible_gpus", .arr #[.str "H100"]), ("eligible_tpus", .arr #[.str "V6E1", .str "V5E1"])]),
    ("available", .arr #[
      .obj #[("accelerator", .str "H100"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "A100"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "V6E1"), ("eligible", .bool true)],
      .obj #[("accelerator", .str "T4"), ("eligible", .bool true)]])]])]
  let oneUsable := accountsBody 1 1
  let emptyNbs := some (.obj #[("notebooks", .arr #[])])
  let freeA100 := colabAvailabilityOf { spec with size := "a100" } oneUsable emptyNbs (some freeAccels)
  let freeT4 := colabAvailabilityOf { spec with size := "t4" } oneUsable emptyNbs (some freeAccels)
  let proA100 := colabAvailabilityOf { spec with size := "a100" } oneUsable emptyNbs (some proAccels)
  let paygV6e := colabAvailabilityOf { spec with size := "v6e1" } oneUsable emptyNbs (some paygAccels)
  let paygH100 := colabAvailabilityOf { spec with size := "h100" } oneUsable emptyNbs (some paygAccels)
  check (freeA100.status == .saturated && freeA100.reason == "accelerator_ineligible" &&
    freeT4.status == .degraded &&
    proA100.status == .available &&
    paygV6e.status == .available &&
    paygH100.status == .saturated && paygH100.reason == "accelerator_ineligible")
    "free-tier accounts without CCU reject paid-only accelerators while Pay-As-You-Go CCU accounts keep TPU/A100 eligibility"

end OrbCore.ManagedProviderColabTests
