/-
  OrbBin.HarnessProxy: how a harness reaches Orb Core's model router (`0 import Lean`).

  One implementation shared by every place that launches a harness on Core's provider
  accounts: Core's own turns and fleet-node turns (`OrbCore`), and missions placed on
  the user's computer with "Core accounts" (`orb-locald`). See
  `docs/CREDENTIAL_OWNERSHIP.md` ("Local missions on Core accounts").
-/
import OrbBin.Json
import OrbBin.PosixExt

namespace OrbBin.HarnessProxy

open OrbBin.Json

/-- What a harness needs to reach Core's model router: its environment, extra CLI arguments,
    and the model name to launch it with. Without it a harness falls back to its own logins
    and model list. The proxy token is a secret: it travels only in `env`, never in `args`. -/
structure HarnessProxySetup where
  env   : Array (String × String) := #[]
  args  : Array String := #[]
  model : Option String := none
  /-- Program to start instead of the binary the caller resolved (Antigravity on Core
      accounts runs `agy` from the path it resolved itself). -/
  bin?  : Option String := none
  /-- Display name of the Core account this turn runs on, when Core chose one. -/
  account? : Option String := none
  /-- Id of that account (Antigravity on Core accounts), for reporting the turn's outcome. -/
  accountId? : Option String := none
  /-- Private home holding the account's lent login; it is removed when the turn ends. -/
  loginHome? : Option String := none
  /-- A Google AI Ultra plan turn on a sign-in Core lent (`OrbCore.GoogleAiPlanAccounts`): the
      turn's lease token and the private directory holding the sign-in. -/
  planLease? : Option String := none
  planHome? : Option String := none
  /-- Only local Core admission can attest a direct Codex turn. Missing
      proxy evidence by itself is insufficient to opt in to native accounting. -/
  directCodex : Bool := false
  /-- Optional teardown for a turn-scoped local loopback HTTPS VPN relay bridge (`orb-locald`). -/
  stopRelay? : Option (IO Unit) := none

def HarnessProxySetup.stopRelay (s : HarnessProxySetup) : IO Unit :=
  match s.stopRelay? with
  | some stop => stop
  | none => pure ()

/-- Harnesses that can take Core's router as their model endpoint. Antigravity (`agy`) has no
    base-URL setting, so it is not one of them. -/
def routerHarnesses : Array String := #["opencode", "pi", "claudecode", "codex", "grok"]

def isRouterHarness (harness : String) : Bool := routerHarnesses.contains harness

/-- Native hooks and their shared policy, staged from the exact binary that launches the turn. -/
def compactionPluginFiles (harness : String) : Array (String × String) :=
  let pause := ("pause.txt", include_str "../harness/compaction/pause.txt")
  let shared := ("guard.mjs", include_str "../harness/compaction/guard.mjs")
  if harness == "pi" then
    #[shared, pause, ("index.js", include_str "../harness/compaction/pi.mjs"),
      ("package.json", "{\"type\":\"module\"}")]
  else
    #[shared, pause, ("index.mjs", include_str "../harness/compaction/index.mjs"),
      ("package.json", include_str "../harness/compaction/package.json"),
      ("opencode-v1.mjs", include_str "../harness/compaction/opencode-v1.mjs"),
      ("opencode-v2.mjs", include_str "../harness/compaction/opencode-v2.mjs")]

private def stageCompactionPlugin (harness dir : String) : IO (Except String Unit) := do
  for (name, source) in compactionPluginFiles harness do
    if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 ((System.FilePath.mk dir) / name) source.toUTF8 then
      return .error e
  return .ok ()


/-- The combined window and maximum completion accepted on one route. -/
structure ModelLimits where
  context : Nat
  output : Nat
  deriving Repr, BEq, Inhabited

def ModelLimits.intersect (a b : ModelLimits) : ModelLimits :=
  ⟨min a.context b.context, min a.output b.output⟩

/-- Defaults for native protocol IDs. Custom account names are operator-editable, so their
    endpoint-specific fallbacks are resolved on Core and travel in the launch grant. -/
def defaultModelLimits (key : String) : ModelLimits :=
  match key with
  -- Direct catalog IDs, verified against https://platform.claude.com/docs/en/models/overview.
  | "anthropic/claude-opus-5-6" | "anthropic/claude-opus-5-5" | "anthropic/claude-opus-5" | "anthropic/claude-fable-5-2"
  | "anthropic/claude-mythos-5-2" | "anthropic/claude-sonnet-5-6" | "anthropic/claude-sonnet-5-5" | "anthropic/claude-sonnet-4-6" =>
    ⟨1000000, 128000⟩
  | _ => if key.startsWith "openai/gpt-" || key.startsWith "gpt-" then ⟨272000, 32000⟩
         else ⟨200000, 32000⟩

abbrev ModelPolicies := Array (String × ModelLimits)

def limitsFor (policies : ModelPolicies) (key : String) : ModelLimits :=
  ((policies.find? (fun p => p.1 == key)).map Prod.snd).getD (defaultModelLimits key)

/-- Wire projection for the authenticated local launch grant. Only model IDs and limits leave Core. -/
def modelPoliciesJson (policies : ModelPolicies) : JVal :=
  .obj (policies.map fun (key, p) =>
    (key, .obj #[("context", .nat p.context), ("output", .nat p.output)]))

def readModelPolicies : JVal → ModelPolicies
  | .obj rows => rows.filterMap fun (key, row) => do
      let ctx ← row.fieldNat? "context"
      let out ← row.fieldNat? "output"
      guard (0 < out && out ≤ ctx && ctx ≤ 1000000000)
      return (key, ⟨ctx, out⟩)
  | _ => #[]

/-- M4-AS rejects Chat Completions with provider error 2013. Keep unrelated aliases exact. -/
def isMiniMaxM4AS (key : String) : Bool :=
  let id := key.toLower
  id == "minimax-m4-as" || id == "minimax/minimax-m4-as"

def openCodeUsesMessages (key : String) : Bool :=
  isMiniMaxM4AS key || key == "minimaxplatform/MiniMax-M4-AS"

/-- OpenCode configuration that routes every request through Core (`OPENCODE_CONFIG_CONTENT`).
    The key is read from `SANDBOXED_PROXY_API_KEY`, never written into the JSON. -/
def openCodeProxyConfigJson (modelKey proxyBaseUrl : String) (mcpRpcUrl? : Option String := none)
    (policies : ModelPolicies := #[]) : String :=
  let limits := limitsFor policies modelKey
  let modelEntry := JVal.obj #[
    ("name", .str modelKey),
    ("attachment", .bool true),
    ("modalities", .obj #[
      ("input", .arr #[.str "text", .str "image"]),
      ("output", .arr #[.str "text"])
    ]),
    ("limit", .obj #[
      ("context", .nat limits.context),
      ("output", .nat limits.output)
    ])
  ]
  let baseFields : Array (String × JVal) := #[
    ("$schema", .str "https://opencode.ai/config.json"),
    ("plugin", .arr #[.str "{env:ORB_COMPACTION_PLUGIN}"]),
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
        ("npm", .str (if openCodeUsesMessages modelKey then "@ai-sdk/anthropic" else "@ai-sdk/openai-compatible")),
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
  ("anthropic/claude-opus-5-6", "Anthropic — Claude Opus 5.6"),
  ("anthropic/claude-opus-5-5", "Anthropic — Claude Opus 5.5"),
  ("anthropic/claude-opus-5", "Anthropic — Claude Opus 5"),
  ("anthropic/claude-fable-5-2", "Anthropic — Claude Fable 5.2"),
  ("anthropic/claude-mythos-5-2", "Anthropic — Claude Mythos 5.2"),
  ("anthropic/claude-sonnet-5-6", "Anthropic — Claude Sonnet 5.6"),
  ("anthropic/claude-sonnet-5-5", "Anthropic — Claude Sonnet 5.5"),
  ("anthropic/claude-sonnet-4-6", "Anthropic — Claude Sonnet 4.6"),
  ("openai/gpt-6.3-astra", "OpenAI — GPT-6.3 Astra"),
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
def piModelsJson (proxyBaseUrl : String) (extraModels : Array (String × String) := #[])
    (policies : ModelPolicies := #[]) : String := Id.run do
  let mut seen : Array String := #[]
  let mut entries : Array JVal := #[]
  let allPairs := defaultPiCatalogEntries ++ extraModels
  for (rawId, rawLabel) in allPairs do
    let cleanId := rawId.trimAscii.toString
    if !cleanId.isEmpty && !seen.contains cleanId then
      seen := seen.push cleanId
      let limits := limitsFor policies cleanId
      let lbl := if rawLabel.trimAscii.toString.isEmpty then cleanId else rawLabel.trimAscii.toString
      entries := entries.push (.obj #[
        ("id", .str cleanId),
        ("name", .str lbl),
        ("reasoning", .bool true),
        ("input", .arr #[.str "text", .str "image"]),
        ("contextWindow", .nat limits.context),
        ("maxTokens", .nat limits.output),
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

def openCodeModelKey (rawModel : String) : String :=
  let raw := rawModel.trimAscii.toString
  let stripped :=
    if raw.startsWith "builtin/" then (raw.drop 8).toString
    else if raw.startsWith "sandboxed-sh/" then (raw.drop 13).toString
    else raw
  if stripped.isEmpty then "smart" else stripped

def policyKeys (harness model : String) (piCatalog : Array (String × String)) : Array String :=
  if harness == "pi" then
    #[normalizePiModelKey model] ++ (defaultPiCatalogEntries ++ piCatalog).map Prod.fst
  else if harness == "opencode" then #[openCodeModelKey model]
  else #[]

/-- Environment, arguments and model for `harness` to use Core's router at `proxyBase`
    (an origin such as `https://core.example` or `http://127.0.0.1:3000`, no `/v1`)
    with a mission proxy token. Harnesses outside `routerHarnesses` are left unchanged. -/
def harnessProxySetup (harness rawModel proxyBase proxyToken : String)
    (policies : ModelPolicies := #[]) : HarnessProxySetup :=
  let raw := rawModel.trimAscii.toString
  if harness == "pi" then
    let key := normalizePiModelKey raw
    { env := #[("SANDBOXED_PROXY_API_KEY", proxyToken), ("PI_OFFLINE", "1")]
      model := some s!"orb/{key}" }
  else if harness == "opencode" then
    let key := openCodeModelKey raw
    { env := #[("SANDBOXED_PROXY_API_KEY", proxyToken),
               ("OPENCODE_CONFIG_CONTENT", openCodeProxyConfigJson key proxyBase none policies)]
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
def piMissionAgentDirEnv (root missionId proxyBase : String) (catalog : Array (String × String))
    (policies : ModelPolicies := #[]) :
    IO (Except String (Array (String × String))) := do
  let safe := !missionId.isEmpty && missionId.length ≤ 128 &&
    missionId.all (fun c => c.isAlphanum || c == '-' || c == '_')
  unless safe do return .error "invalid_mission_id"
  let dir := s!"{root}/pi-home/{missionId}"
  IO.FS.createDirAll s!"{dir}/sessions"
  let owner : IO.AccessRight := { read := true, write := true, execution := true }
  IO.setAccessRights dir { user := owner }
  IO.FS.writeFile s!"{dir}/models.json" (piModelsJson proxyBase catalog policies)
  IO.setAccessRights s!"{dir}/models.json" { user := { read := true, write := true } }
  if let .error e ← stageCompactionPlugin "pi" s!"{dir}/extensions/orb-compaction" then return .error e
  return .ok #[("PI_CODING_AGENT_DIR", dir)]

/-- `harnessProxySetup` plus the per-host environment both Core and `orb-locald` add: a
    per-mission `CODEX_HOME` for Codex and `PI_CODING_AGENT_DIR` for Pi, under `stateRoot`.
    `piCatalog` adds models to Pi's default catalog (Core passes everything the owner can route). -/
def harnessProxySetupWithHome (harness rawModel proxyBase proxyToken stateRoot missionId : String)
    (piCatalog : Array (String × String) := #[]) (policies : ModelPolicies := #[]) : IO (Except String HarnessProxySetup) := do
  let s := harnessProxySetup harness rawModel proxyBase proxyToken policies
  if harness == "opencode" then
    unless !missionId.isEmpty && missionId.length ≤ 128 &&
        missionId.all (fun c => c.isAlphanum || c == '-' || c == '_') do return .error "invalid_mission_id"
    let dir := s!"{stateRoot}/opencode-home/{missionId}/orb-compaction"
    if let .error e ← stageCompactionPlugin harness dir then return .error e
    return .ok { s with env := s.env.push ("ORB_COMPACTION_PLUGIN", dir) }
  let key := normalizePiModelKey rawModel
  let home : Except String (Array (String × String)) ←
    if harness == "codex" then codexMissionHomeEnv stateRoot missionId
    else if harness == "pi" then piMissionAgentDirEnv stateRoot missionId proxyBase (#[(key, key)] ++ piCatalog) policies
    else pure (.ok #[])
  match home with
  | .error e => return .error e
  | .ok env => return .ok { s with env := s.env ++ env }

/-! ## Antigravity on Core accounts, on the user's computer

`agy` takes no base URL or API key, and it checks the account's identity with Google directly
(`www.googleapis.com/oauth2/v2/userinfo`), so it needs the account's own login. A local turn
therefore runs as a fleet node's does: Core lends the chosen account's login, which is written
only into the mission's private home (`antigravityLoginDocument`, the node slot's shape), and
every request of the CLI and of the commands it runs leaves through that account's VPN exit
via Core's account relay (`antigravityTurnEnv`). See `docs/ANTIGRAVITY.md` ("Local missions on
Core accounts"). -/

/-- The CLI's login file (`<home>/.gemini/antigravity-cli/antigravity-oauth-token`) for an
    account login. One shape for a node's account slot (`OrbNode.FileBrowser.installAntigravityAuth`),
    a Core-host turn (`RemoteDispatch.installCoreHostAntigravityLogin`) and a local turn. An empty
    `refreshToken` is left out: the CLI then runs on the access token until it expires (a local
    turn, where no refresh token leaves Core). -/
def antigravityLoginDocument (accessToken refreshToken expiryIso : String) : String :=
  let refresh := if refreshToken.isEmpty then #[] else #[("refresh_token", JVal.str refreshToken)]
  renderCompact (.obj #[
    ("auth_method", .str "consumer"),
    ("token", .obj (#[
      ("access_token", .str accessToken),
      ("token_type", .str "Bearer")] ++ refresh ++ #[
      ("expiry", .str expiryIso)]))])

/-- Revision of the local Antigravity client, sent with every local grant request.
    1: #2365. 2: #2376, the relay launcher could not use the desktop keyring. 3: the account's
    own login in the mission home, all egress through its VPN exit. Bump it with any change
    Core must insist on. -/
def antigravityRelayProtocol : Nat := 3

/-- The oldest local client Core lends an account to (`local_client_outdated` below it):
    revisions 1 and 2 ran the relay launcher, which Google's identity check always refuses. -/
def minAntigravityRelayProtocol : Nat := 3

/-- The plain refusal a client below `minAntigravityRelayProtocol` gets, shown as-is. -/
def localClientOutdatedMessage (clientBuild : String) : String :=
  let b := clientBuild.trimAscii.toString
  let shown := if !b.isEmpty && b.length ≤ 40 && b.all (fun c => c.isAlphanum || c == '-' || c == '.') then b else "unknown"
  s!"Your Orb desktop is out of date (build {shown}). Run `rebuild`, then reopen Orb."

/-- Makes `agy` (1.5.21+) read its login only from `$HOME/.gemini/antigravity-cli/antigravity-oauth-token`.
    Without it, on a machine with a desktop session (a laptop node), `agy` signs in from the OS
    keyring before that file, so a turn Core started on one account ran as the machine owner's
    own Google account and that account's 429 parked the chosen one (9 Dec 2026, m2air). Every
    turn that runs `agy` on a login Orb wrote carries it: node turns
    (`RemoteDispatch.prepareRemoteHarnessCommand`) and local ones (`antigravityTurnEnv`). -/
def antigravityFileLoginEnv : String × String := ("AGY_CLI_FORCE_FILE_TOKEN_STORAGE", "1")

/-- Environment of a local Antigravity turn in the mission's private `home`: the CLI reads the
    login there and never the keyring (`antigravityFileLoginEnv`; nor can it reach the desktop
    session bus: Go clients fall back to `$XDG_RUNTIME_DIR/bus`), reads no config of the user's,
    and sends every request through `proxyEnv` (the account relay,
    `RemoteDispatch.antigravityVpnProxyEnvPairs`). -/
def antigravityTurnEnv (home : String) (proxyEnv : Array (String × String)) : Array (String × String) :=
  #[("HOME", home),
    ("XDG_RUNTIME_DIR", s!"{home}/.orb-runtime"),
    ("DBUS_SESSION_BUS_ADDRESS", s!"unix:path={home}/.orb-runtime/no-session-bus"),
    ("XDG_CONFIG_HOME", s!"{home}/.config"),
    antigravityFileLoginEnv] ++ proxyEnv

end OrbBin.HarnessProxy
