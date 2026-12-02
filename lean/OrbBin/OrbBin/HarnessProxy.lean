/-
  OrbBin.HarnessProxy: how a harness reaches Orb Core's model router (`0 import Lean`).

  One implementation shared by every place that launches a harness on Core's provider
  accounts: Core's own turns and fleet-node turns (`OrbCore`), and missions placed on
  the user's computer with "Core accounts" (`orb-locald`). See
  `docs/CREDENTIAL_OWNERSHIP.md` ("Local missions on Core accounts").
-/
import OrbBin.Json

namespace OrbBin.HarnessProxy

open OrbBin.Json

/-- What a harness needs to reach Core's model router: its environment, extra CLI arguments,
    and the model name to launch it with. Without it a harness falls back to its own logins
    and model list. The proxy token is a secret: it travels only in `env`, never in `args`. -/
structure HarnessProxySetup where
  env   : Array (String × String) := #[]
  args  : Array String := #[]
  model : Option String := none
  /-- Program to start instead of the harness's own binary; the harness binary is then the
      last of `args` (Antigravity on a Core grant starts under `antigravityRelayLauncher`). -/
  bin?  : Option String := none
  /-- Display name of the Core account this turn runs on, when Core chose one. -/
  account? : Option String := none

/-- Harnesses that can take Core's router as their model endpoint. Antigravity (`agy`) has no
    base-URL setting, so it is not one of them. -/
def routerHarnesses : Array String := #["opencode", "pi", "claudecode", "codex", "grok"]

def isRouterHarness (harness : String) : Bool := routerHarnesses.contains harness

/-- OpenCode configuration that routes every request through Core (`OPENCODE_CONFIG_CONTENT`).
    The key is read from `SANDBOXED_PROXY_API_KEY`, never written into the JSON. -/
def openCodeProxyConfigJson (modelKey proxyBaseUrl : String) (mcpRpcUrl? : Option String := none) : String :=
  let low := modelKey.toLower
  let ctxLimit : Nat := if (low.splitOn "gpt-").length > 1 then 272000 else 200000
  let modelEntry := JVal.obj #[
    ("name", .str modelKey),
    ("attachment", .bool true),
    ("modalities", .obj #[
      ("input", .arr #[.str "text", .str "image"]),
      ("output", .arr #[.str "text"])
    ]),
    ("limit", .obj #[
      ("context", .nat ctxLimit),
      ("output", .nat 32000)
    ])
  ]
  let baseFields : Array (String × JVal) := #[
    ("$schema", .str "https://opencode.ai/config.json"),
    ("permission", .obj #[
      ("*", .str "allow"),
      ("external_directory", .obj #[("*", .str "allow")]),
      ("doom_loop", .str "allow"),
      ("read", .obj #[("*", .str "allow")])
    ]),
    -- Keep the v1 `provider`/`npm`/`options` schema (and omit v2-only `update: "disable"`):
    -- OpenCode v2 accepts it cleanly, while OpenCode v1.19.x on fleet workers rejects v2-only
    -- keys and drops the entire `OPENCODE_CONFIG_CONTENT` (breaking `builtin/smart` & `/btw`).
    ("provider", .obj #[
      ("builtin", .obj #[
        ("npm", .str "@ai-sdk/openai-compatible"),
        ("name", .str "Builtin"),
        ("models", .obj #[(modelKey, modelEntry)]),
        ("options", .obj #[
          ("baseURL", .str s!"{proxyBaseUrl}/v1"),
          ("apiKey", .str "{env:SANDBOXED_PROXY_API_KEY}"),
          ("timeout", .nat 900000)
        ])
      ])
    ])
  ]
  let topFields :=
    match mcpRpcUrl? with
    | some rpcUrl =>
      if !rpcUrl.isEmpty then
        baseFields.push ("mcp", .obj #[
          ("sandboxed", .obj #[
            ("type", .str "remote"),
            ("url", .str rpcUrl),
            ("headers", .obj #[
              ("Authorization", .str "Bearer {env:SANDBOXED_MCP_TOKEN}")
            ]),
            ("enabled", .bool true),
            ("timeout", .nat 60000)
          ])
        ])
      else baseFields
    | none => baseFields
  renderCompact (.obj topFields)

/-- Normalize a Pi model identifier to the Orb catalog key (e.g. `builtin/smart`, `anthropic/claude-opus-5-5`). -/
def normalizePiModelKey (rawModel : String) : String :=
  let raw := rawModel.trimAscii.toString
  let unprefixed :=
    if raw.startsWith "orb/" then (raw.drop 4).toString
    else if raw.startsWith "sandboxed-sh/" then (raw.drop 13).toString
    else raw
  if unprefixed.isEmpty then "builtin/smart" else unprefixed

/-- Default Orb Core routable model catalog exposed in Pi's `models.json` so mid-session
    `set_model` can switch to any Orb routing chain or curated provider model without restart. -/
def defaultPiCatalogEntries : Array (String × String) := #[
  ("builtin/smart", "Routing — Smart"),
  ("builtin/fast", "Routing — Fast"),
  ("builtin/research", "Routing — Research"),
  ("builtin/best", "Routing — Best"),
  ("anthropic/claude-opus-5-5", "Anthropic — Claude Opus 5.5"),
  ("anthropic/claude-opus-5", "Anthropic — Claude Opus 5"),
  ("anthropic/claude-fable-5-2", "Anthropic — Claude Fable 5.2"),
  ("anthropic/claude-mythos-5-2", "Anthropic — Claude Mythos 5.2"),
  ("anthropic/claude-sonnet-5-5", "Anthropic — Claude Sonnet 5.5"),
  ("anthropic/claude-sonnet-4-6", "Anthropic — Claude Sonnet 4.6"),
  ("openai/gpt-6.2-sol", "OpenAI — GPT-6.2 Sol"),
  ("openai/gpt-6.1-sol", "OpenAI — GPT-6.1 Sol"),
  ("openai/gpt-6-astra", "OpenAI — GPT-6 Astra"),
  ("xai/grok-4.7", "xAI — Grok 4.7"),
  ("muse/muse-wonder-1.0", "Meta Muse — Muse Wonder 1.0"),
  ("muse/muse-ember-1.0", "Meta Muse — Muse Ember 1.0"),
  ("muse/muse-spark-1.3-contributor", "Meta Muse — Muse Spark 1.3 Contributor"),
  ("muse/muse-spark-1.3", "Meta Muse — Muse Spark 1.3")
]

/-- How Pi's `models.json` names the proxy key: a `!command` that prints `SANDBOXED_PROXY_API_KEY`
    from Pi's own environment. It is the one form every Pi we run reads the same way: Pi 0.73
    resolves a bare value as an environment variable name, but Pi 1.7 (the node CLI bundle) takes
    a bare value literally and only expands `$NAME` (which Pi 0.73 takes literally). A bare name
    sent the string `SANDBOXED_PROXY_API_KEY` as the key: `401 unauthorized_proxy` (1 Dec 2026). -/
def piProxyApiKeyRef : String := "!printenv SANDBOXED_PROXY_API_KEY"

/-- Render Pi's `models.json` exposing the full Orb Core routable catalog under provider `"orb"`.
    One implementation for node turns (`RemoteDispatch`), Core-host turns and `orb-locald`.
    `apiKey` is `piProxyApiKeyRef`, which Pi resolves from its environment, so no literal
    secret is ever written to `models.json` or passed via `argv`. -/
def piModelsJson (proxyBaseUrl : String) (extraModels : Array (String × String) := #[]) : String := Id.run do
  let mut seen : Array String := #[]
  let mut entries : Array JVal := #[]
  let allPairs := defaultPiCatalogEntries ++ extraModels
  for (rawId, rawLabel) in allPairs do
    let cleanId := rawId.trimAscii.toString
    if !cleanId.isEmpty && !seen.contains cleanId then
      seen := seen.push cleanId
      let low := cleanId.toLower
      let ctxWindow : Nat :=
        if (low.splitOn "claude-").length > 1 then 1000000
        else if (low.splitOn "gpt-").length > 1 then 272000
        else 200000
      let lbl := if rawLabel.trimAscii.toString.isEmpty then cleanId else rawLabel.trimAscii.toString
      entries := entries.push (.obj #[
        ("id", .str cleanId),
        ("name", .str lbl),
        ("reasoning", .bool true),
        ("input", .arr #[.str "text", .str "image"]),
        ("contextWindow", .nat ctxWindow),
        ("maxTokens", .nat 32000),
        ("cost", .obj #[("input", .nat 0), ("output", .nat 0), ("cacheRead", .nat 0), ("cacheWrite", .nat 0)])
      ])
  return renderCompact (.obj #[
    ("providers", .obj #[
      ("orb", .obj #[
        ("baseUrl", .str s!"{proxyBaseUrl}/v1"),
        ("api", .str "openai-completions"),
        ("apiKey", .str piProxyApiKeyRef),
        ("authHeader", .bool true),
        ("models", .arr entries)
      ])
    ])
  ])

/-- Environment, arguments and model for `harness` to use Core's router at `proxyBase`
    (an origin such as `https://core.example` or `http://127.0.0.1:3000`, no `/v1`)
    with a mission proxy token. Harnesses outside `routerHarnesses` are left unchanged. -/
def harnessProxySetup (harness rawModel proxyBase proxyToken : String) : HarnessProxySetup :=
  let raw := rawModel.trimAscii.toString
  if harness == "pi" then
    let key := normalizePiModelKey raw
    { env := #[("SANDBOXED_PROXY_API_KEY", proxyToken), ("PI_OFFLINE", "1")]
      model := some s!"orb/{key}" }
  else if harness == "opencode" then
    let stripped :=
      if raw.startsWith "builtin/" then (raw.drop 8).toString
      else if raw.startsWith "sandboxed-sh/" then (raw.drop 13).toString
      else raw
    let key := if stripped.isEmpty then "smart" else stripped
    { env := #[("SANDBOXED_PROXY_API_KEY", proxyToken),
               ("OPENCODE_CONFIG_CONTENT", openCodeProxyConfigJson key proxyBase)]
      model := some s!"builtin/{key}" }
  else if harness == "claudecode" then
    let bare := if raw.startsWith "anthropic/" then (raw.drop 10).toString else raw
    { env := #[("ANTHROPIC_BASE_URL", proxyBase), ("ANTHROPIC_AUTH_TOKEN", proxyToken)]
      model := if bare.isEmpty then none else some bare }
  else if harness == "codex" then
    let bare := if raw.startsWith "openai/" then (raw.drop 7).toString else raw
    { env := #[("SANDBOXED_PROXY_API_KEY", proxyToken)]
      args := #["-c", "model_provider=\"sandboxed\"",
                "-c", "model_providers.sandboxed.name=\"Sandboxed\"",
                "-c", s!"model_providers.sandboxed.base_url=\"{proxyBase}/v1\"",
                "-c", "model_providers.sandboxed.wire_api=\"responses\"",
                "-c", "model_providers.sandboxed.env_key=\"SANDBOXED_PROXY_API_KEY\""]
      model := if bare.isEmpty then none else some bare }
  else if harness == "grok" then
    let bare := if raw.startsWith "xai/" then (raw.drop 4).toString else raw
    { env := #[("GROK_XAI_API_BASE_URL", proxyBase), ("XAI_API_KEY", proxyToken)]
      model := if bare.isEmpty then none else some bare }
  else
    { model := if raw.isEmpty then none else some raw }

/-- Codex keeps its sessions (for `resume`) and config in `CODEX_HOME`. A routed Codex gets a
    home of its own per mission under `root`, so it never reads the user's or root's
    `~/.codex` (whose login and MCP servers would bypass or stall the router). Mission ids
    are path components, so only `[A-Za-z0-9_-]` is accepted. -/
def codexMissionHomeEnv (root missionId : String) : IO (Except String (Array (String × String))) := do
  let safe := !missionId.isEmpty && missionId.length ≤ 128 &&
    missionId.all (fun c => c.isAlphanum || c == '-' || c == '_')
  unless safe do return .error "invalid_mission_id"
  let dir := s!"{root}/codex-home/{missionId}"
  IO.FS.createDirAll dir
  return .ok #[("CODEX_HOME", dir)]

/-- Pi reads its providers and models from `PI_CODING_AGENT_DIR`. A routed Pi gets a directory of
    its own per mission under `root` (`0700`) whose `models.json` (`piModelsJson`, no secret: the
    key stays in `SANDBOXED_PROXY_API_KEY`) declares provider `orb` at Core's router, the same
    file node turns stage. Without it Pi knows no `orb/...` model and exits 1. -/
def piMissionAgentDirEnv (root missionId proxyBase : String) (catalog : Array (String × String)) :
    IO (Except String (Array (String × String))) := do
  let safe := !missionId.isEmpty && missionId.length ≤ 128 &&
    missionId.all (fun c => c.isAlphanum || c == '-' || c == '_')
  unless safe do return .error "invalid_mission_id"
  let dir := s!"{root}/pi-home/{missionId}"
  IO.FS.createDirAll s!"{dir}/sessions"
  let owner : IO.AccessRight := { read := true, write := true, execution := true }
  IO.setAccessRights dir { user := owner }
  IO.FS.writeFile s!"{dir}/models.json" (piModelsJson proxyBase catalog)
  IO.setAccessRights s!"{dir}/models.json" { user := { read := true, write := true } }
  return .ok #[("PI_CODING_AGENT_DIR", dir)]

/-- `harnessProxySetup` plus the per-host environment both Core and `orb-locald` add: a
    per-mission `CODEX_HOME` for Codex and `PI_CODING_AGENT_DIR` for Pi, under `stateRoot`.
    `piCatalog` adds models to Pi's default catalog (Core passes everything the owner can route). -/
def harnessProxySetupWithHome (harness rawModel proxyBase proxyToken stateRoot missionId : String)
    (piCatalog : Array (String × String) := #[]) : IO (Except String HarnessProxySetup) := do
  let s := harnessProxySetup harness rawModel proxyBase proxyToken
  let key := normalizePiModelKey rawModel
  let home : Except String (Array (String × String)) ←
    if harness == "codex" then codexMissionHomeEnv stateRoot missionId
    else if harness == "pi" then piMissionAgentDirEnv stateRoot missionId proxyBase (#[(key, key)] ++ piCatalog)
    else pure (.ok #[])
  match home with
  | .error e => return .error e
  | .ok env => return .ok { s with env := s.env ++ env }

/-! ## Antigravity on a Core grant

`agy` takes no base URL or API key, so it cannot use the router above. Instead it runs under
the launcher Core's native holder uses (`antigravity_native_launch.py`): the launcher writes a
login into a private home whose only secret is a random loopback nonce, points `agy` at a
loopback relay (`CLOUD_CODE_URL`), and the relay forwards Cloud Code calls to Core's
`/api/native/antigravity` with the grant (`orb-agy-v1_…`). Core attaches the chosen account's
Google token and sends the call through that account's route (its VPN exit, or Direct from
Core). The Google login never leaves Core. See `docs/ANTIGRAVITY.md` ("Local missions on Core
accounts"). -/

/-- The launcher, run as `python3 -I -c <launcher> <agy> <agy arguments…>`.
    Lake does not rebuild this module when only the `.py` changes, so an incremental build can
    embed an old launcher: `orb-locald-test` compares this string with the file in the
    repository (`core_accounts_antigravity_launcher_matches_source`). Launcher revision:
    2026-11-30, no desktop keyring (D-Bus, `XDG_RUNTIME_DIR`, `XDG_CONFIG_HOME`). -/
def antigravityRelayLauncher : String := include_str "antigravity_native_launch.py"

/-- Revision of the launcher and its relay that this build ships, sent with every local grant
    request. 1: #2365. 2: #2376, the CLI cannot use the desktop keyring's own Google login and
    relay refusals are named. Bump it with any launcher change that Core must insist on. -/
def antigravityRelayProtocol : Nat := 2

/-- The oldest relay Core lends an account to (`local_client_outdated` below it). -/
def minAntigravityRelayProtocol : Nat := 2

/-- The plain refusal a client below `minAntigravityRelayProtocol` gets, shown as-is. -/
def localClientOutdatedMessage (clientBuild : String) : String :=
  let b := clientBuild.trimAscii.toString
  let shown := if !b.isEmpty && b.length ≤ 40 && b.all (fun c => c.isAlphanum || c == '-' || c == '.') then b else "unknown"
  s!"Your Orb desktop is out of date (build {shown}). Run `rebuild`, then reopen Orb."

/-- Setup for one Antigravity turn on a Core grant: `python` runs the launcher, which starts
    `agyBin` with `HOME = home`. `coreBase` must be Core's HTTPS origin (the launcher refuses
    anything else); the grant travels only in `env`. -/
def antigravityGrantSetup (python agyBin coreBase grant home model account : String) : HarnessProxySetup :=
  { env := #[("ORB_NATIVE_ANTIGRAVITY_TOKEN", grant),
             ("CLOUD_CODE_URL", coreBase ++ "/api/native/antigravity"),
             ("ORB_NATIVE_ANTIGRAVITY_HOME", home)]
    args := #["-I", "-c", antigravityRelayLauncher, agyBin]
    model := if model.isEmpty then none else some model
    bin? := some python
    account? := if account.isEmpty then none else some account }

end OrbBin.HarnessProxy
