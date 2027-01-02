import OrbCore.RemoteDispatch

/-! Turns that Core runs itself (the "Core" target) reach models through Core's router,
    exactly like node turns: same aliases, a mission proxy token, no host logins. -/
namespace OrbCore.HarnessProxyTests
open OrbCore.RemoteDispatch
open OrbBin.HarnessProxy

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"harness proxy: {label}")

private def hasSub (s pat : String) : Bool := (s.splitOn pat).length > 1

private def envOf (s : HarnessProxySetup) (k : String) : Option String :=
  (s.env.find? (fun (ek, _) => ek == k)).map Prod.snd

def run : IO Unit := do
  let base := "http://127.0.0.1:3000"
  let oc := harnessProxySetup "opencode" "builtin/smart" base "tok"
  check (oc.model == some "builtin/smart") "opencode keeps the router alias"
  check (envOf oc "SANDBOXED_PROXY_API_KEY" == some "tok") "opencode gets the mission proxy token"
  let ocCfg := (envOf oc "OPENCODE_CONFIG_CONTENT").getD ""
  check ((ocCfg.splitOn s!"{base}/v1").length > 1) "opencode config points at Core's router"
  check ((ocCfg.splitOn "\"provider\":").length > 1 &&
         (ocCfg.splitOn "\"npm\":\"@ai-sdk/openai-compatible\"").length > 1 &&
         (ocCfg.splitOn "\"options\":").length > 1 &&
         (ocCfg.splitOn "\"providers\":").length == 1 &&
         (ocCfg.splitOn "\"update\":").length == 1)
    "opencode config uses v1/v2-compatible provider/npm/options schema (accepted by both 1.19.x and 2.x)"
  check ((harnessProxySetup "opencode" "" base "tok").model == some "builtin/smart") "opencode defaults to smart"
  check ((harnessProxySetup "opencode" "openai/gpt-6-astra" base "tok").model == some "builtin/openai/gpt-6-astra")
    "a provider model goes through the router, not the host's provider login"
  check (defaultModelLimits "anthropic/claude-fable-5-2" == ⟨1000000, 128000⟩ &&
      defaultModelLimits "other/claude-fable-5-2" == ⟨200000, 32000⟩)
    "direct Anthropic retains its published million-token window without lending it to unrelated gateways"
  let flat := OrbCore.ProviderUsageAndLogin.discoveryModelMetadata
    (.obj #[("max_completion_tokens", .nat 8192)]) "example"
  check (flat.fieldNat? "output_limit" == some 8192) "preserve an endpoint completion cap without a context field"
  let model := "infistar/gemini-4-carbon"
  let carbonMeta := OrbCore.ProviderUsageAndLogin.discoveryModelMetadata
    (.obj #[("context_length", .nat 200000), ("top_provider",
      .obj #[("context_length", .nat 360000), ("max_completion_tokens", .nat 51712)])]) "gemini-4-carbon"
  let url := "https://gateway.test/v1"
  let record := OrbCore.ProviderUsageAndLogin.recordAccountModelLimits
  let accounts := record (.obj #[]) "custom" "acct" (url ++ "/models") #[carbonMeta]
  let accounts := record accounts "groq" "a" (url ++ "/models") #[carbonMeta]
  let accounts := record accounts "groq" "b" (url ++ "/models") #[carbonMeta.setField "context_limit" (.nat 123456)]
  let discovery := OrbBin.Json.JVal.obj #[("account_limits", accounts)]
  let resolve := OrbCore.ProviderUsageAndLogin.accountModelLimits discovery
  let limits := resolve "custom" "acct" url "gemini-4-carbon"
    (some {id := "gemini-4-carbon", contextLimit? := some 425000}) .null
  check (limits == ⟨425000, 51712⟩ &&
      resolve "custom" "other-account" url "gemini-4-carbon" none .null == ⟨200000, 32000⟩ &&
      resolve "custom" "acct" "https://new.test/v1" "gemini-4-carbon" none .null == ⟨200000, 32000⟩)
    "account overrides win per field; neither sibling accounts nor changed endpoints borrow discovery"
  check ((resolve "groq" "a" url "gemini-4-carbon" none .null).context == 360000 &&
      (resolve "groq" "b" url "gemini-4-carbon" none .null).context == 123456)
    "two accounts of one builtin provider retain their own last successful limits"
  check (resolve "custom" "unrelated" "https://infistar.ai/v1/" "gemini-4-neon" none .null == ⟨1048576, 65536⟩ &&
      resolve "custom" "unrelated" "https://evil.test/v1" "gemini-4-neon" none .null == ⟨200000, 32000⟩ &&
      defaultModelLimits "infistar/gemini-4-neon" == ⟨200000, 32000⟩)
    "only the verified endpoint receives the checked-in fallback, regardless of account name"
  let policies := #[(model, limits)]
  let cfg := openCodeProxyConfigJson model base none policies
  for key in #["minimax/MiniMax-M4-AS", "minimax-m4-as", "builtin/minimax/minimax-m4-as", "minimaxplatform/MiniMax-M4-AS"] do
    let setup := harnessProxySetup "opencode" key base "test-proxy-secret"
    let config := (envOf setup "OPENCODE_CONFIG_CONTENT").getD ""
    check (hasSub config "@ai-sdk/anthropic" && hasSub config s!"{base}/v1" &&
        hasSub config "{env:SANDBOXED_PROXY_API_KEY}" && !hasSub config "test-proxy-secret")
      "OpenCode M4-AS uses Messages through Core with only a proxy key reference"
  check (hasSub (openCodeProxyConfigJson "minimax/MiniMax-M4" base) "@ai-sdk/openai-compatible")
    "ordinary M4 retains Chat Completions"
  let piCfg := piModelsJson base #[(model, model)] policies
  check (readModelPolicies (modelPoliciesJson policies) == policies &&
      (cfg.splitOn "\"limit\":{\"context\":425000,\"output\":51712}").length == 2 &&
      (piCfg.splitOn "\"contextWindow\":425000,\"maxTokens\":51712").length == 2)
    "one Core policy survives local grants and configures OpenCode and Pi identically"
  let cc := harnessProxySetup "claudecode" "anthropic/claude-fable-5-2" base "tok"
  check (cc.model == some "claude-fable-5-2") "claude model is bare"
  check (envOf cc "ANTHROPIC_BASE_URL" == some base && envOf cc "ANTHROPIC_AUTH_TOKEN" == some "tok")
    "claude talks to Core's router with the mission token"
  check ((harnessProxySetup "claudecode" "" base "tok").model == none) "claude keeps its own default model"
  let cx := harnessProxySetup "codex" "openai/gpt-6-astra" base "tok"
  check (cx.model == some "gpt-6-astra") "codex model is bare"
  check (cx.args.contains s!"model_providers.sandboxed.base_url=\"{base}/v1\"") "codex provider points at Core's router"
  check (envOf cx "SANDBOXED_PROXY_API_KEY" == some "tok") "codex gets the mission proxy token"
  let gk := harnessProxySetup "grok" "xai/grok-5" base "tok"
  check (gk.model == some "grok-5") "grok model strips xai/ prefix"
  check (envOf gk "GROK_XAI_API_BASE_URL" == some base && envOf gk "XAI_API_KEY" == some "tok")
    "grok talks to Core's router with the mission token"
  let other := harnessProxySetup "custom" "custom-1" base "tok"
  check (other.env.isEmpty && other.args.isEmpty && other.model == some "custom-1") "other harnesses are unchanged"
  -- Core's own turns and orb-locald's "Core accounts" turns share this: a routed Codex gets a
  -- home of its own per mission (Core passes `<root>/core-turns`, keeping its existing path).
  IO.FS.withTempDir fun d => do
    let root := s!"{d}/core-turns"
    match ← harnessProxySetupWithHome "codex" "openai/gpt-6-astra" base "tok" root "m-1" with
    | .ok s =>
      check (envOf s "CODEX_HOME" == some s!"{root}/codex-home/m-1" && s.args == cx.args && s.model == cx.model)
        "routed codex gets a per-mission CODEX_HOME on top of the shared setup"
      check (← System.FilePath.isDir s!"{root}/codex-home/m-1") "the codex home exists before launch"
    | .error e => check false s!"codex home setup failed: {e}"
    check ((← harnessProxySetupWithHome "codex" "" base "tok" root "../x").toOption.isNone)
      "a mission id that is not a plain path component is refused"
    match ← harnessProxySetupWithHome "claudecode" "" base "tok" root "m-1" with
    | .ok s => check (s.env == (harnessProxySetup "claudecode" "" base "tok").env) "claude needs no extra home"
    | .error e => check false s!"claude setup failed: {e}"
    -- A routed Pi gets the same per-mission `models.json` a node turn stages (30 Nov: Core-host Pi
    -- exited 1 with `Model "orb/orbfault/fault-ok" not found` because it had none).
    match ← harnessProxySetupWithHome "pi" "orbfault/fault-ok" base "tok" root "m-pi" #[("custom/x", "Custom X")] with
    | .ok s =>
      let dir := s!"{root}/pi-home/m-pi"
      check (envOf s "PI_CODING_AGENT_DIR" == some dir && envOf s "SANDBOXED_PROXY_API_KEY" == some "tok" &&
          s.model == some "orb/orbfault/fault-ok")
        "routed pi gets PI_CODING_AGENT_DIR, the proxy key and the orb/ model"
      let modelsRaw ← IO.FS.readFile s!"{dir}/models.json"
      let models := ((OrbBin.Json.parse modelsRaw).toOption.getD .null).fieldOrNull "providers" |>.fieldOrNull "orb"
      let ids := ((models.fieldArr? "models").getD #[]).filterMap (·.fieldStr? "id")
      check (models.fieldStr? "baseUrl" == some s!"{base}/v1" && models.fieldStr? "apiKey" == some "!printenv SANDBOXED_PROXY_API_KEY" &&
          ids.contains "orbfault/fault-ok" && ids.contains "custom/x" && ids.contains "builtin/smart")
        s!"pi's models.json declares provider orb at Core's router with the mission's model and the catalog: {ids}"
      check ((modelsRaw.splitOn "tok\"").length == 1) "pi's models.json holds no proxy token"
      check (modelsRaw == piModelsJson base #[("orbfault/fault-ok", "orbfault/fault-ok"), ("custom/x", "Custom X")])
        "the Core-host models.json is the one implementation node turns use"
    | .error e => check false s!"pi agent dir setup failed: {e}"
  -- A failed one-shot turn keeps the scrubbed tail of its stderr, never just its exit code.
  IO.FS.withTempDir fun d => do
    let errPath := s!"{d}/run.stderr"
    IO.FS.writeFile errPath ("boot noise\n".pushn 'x' 900 ++ "\nError: Model \"orb/x\" not found. key=sk-ant-REDACTMEREDACTMEREDACTME01\n")
    let msg? ← OrbBin.ClaudeControl.oneShotExitError "pi" 1 (some errPath)
    let msg := msg?.getD ""
    check (msg.startsWith "pi exited with code 1: " && (msg.splitOn "Model \"orb/x\" not found").length > 1 &&
        (msg.splitOn "REDACTME").length == 1 && msg.length < 700)
      s!"a failed turn's error carries the bounded, scrubbed stderr tail: {msg}"
    check (!(← System.FilePath.pathExists errPath)) "the stderr file is removed once read"
    check ((← OrbBin.ClaudeControl.oneShotExitError "pi" 1 none) == some "pi exited with code 1")
      "without stderr the code alone is reported"
    check ((← OrbBin.ClaudeControl.oneShotExitError "pi" 0 none).isNone) "exit 0 is no error"
    IO.FS.writeFile errPath ("encoded-fragment".pushn 'X' 70000)
    let crash ← OrbBin.ClaudeControl.oneShotExitError "codex" 101 (some errPath)
      (some "[orb:stream_incomplete] stale error")
    check (crash == some OrbBin.ClaudeControl.codexCrashMessage && !(← System.FilePath.pathExists errPath))
      "exit 101 supersedes prior protocol errors and removes the private stderr file"
  let receipt := OrbBin.Json.JVal.obj #[("exit_code", .num "101"), ("error", .str "irrelevant")]
  let old := OrbBin.Json.JVal.obj #[("error", .str "command exited with Some(101)")]
  check (codexCrashReceipt "codex" "failed" receipt && codexCrashReceipt "codex" "failed" old &&
      !codexCrashReceipt "codex" "cancelled" receipt && !codexCrashReceipt "pi" "failed" receipt &&
      !codexCrashReceipt "codex" "failed" (old.setField "exit_code" (.num "2")))
    "the failed Codex process receipt owns crash recovery"
  let encoded := ("partial-output".pushn 'x' 65500) ++ "[orb:stream_incomplete]"
  for err in ["command exited with code 101", "command exited with Some(101): encoded-fragment"] do
    let msg := remoteExitError "codex" err encoded
    let payload := OrbBin.ClaudeControl.codexCrashPayload
    check (msg == OrbBin.ClaudeControl.codexCrashMessage &&
        payload.fieldStr? "code" == some "codex_exit_101" && payload.fieldBool? "retryable" == some false &&
        (classifyTransientTurnFailureText? msg).isNone)
      "a partial record never becomes a crash diagnostic or automatic replay instruction"
  -- A node job that exits 1 shows what the harness last printed (job 7bad7f4b on ashur, Pi 0.73.1):
  -- protocol records skipped, secrets scrubbed, a few lines only; older nodes' `Some(1)` too.
  let jobLog := "{\"type\":\"session\",\"id\":\"s1\"}\nstarting with key=sk-ant-REDACTMEREDACTMEREDACTME01\n" ++
    "Error: Unknown provider \"google-ai-ultra\". Use --list-models to see available providers/models.\n"
  for nodeErr in ["command exited with code 1", "command exited with Some(1)"] do
    let msg := remoteExitError "pi" nodeErr jobLog
    check (msg.startsWith "pi exited with code 1: " && hasSub msg "Unknown provider \"google-ai-ultra\"" &&
        !hasSub msg "REDACTME" && !hasSub msg "\"type\"" && !hasSub msg "Some(")
      s!"a failed node job's error carries the harness's last scrubbed lines: {msg}"
  check (remoteExitError "pi" "command exited with code 1" "" == "pi exited with code 1") "without a log the code alone"
  check (remoteExitError "pi" "command exited with code 137: killed by cgroup OOM limit" jobLog ==
      "[orb:harness_out_of_memory] pi exited with code 137: killed by cgroup OOM limit") "the node's own detail is kept"
  -- Mission 0709299d (22 Dec 2026): a bare 137 matched no code, so a goal failed with no retry.
  let killed := remoteExitError "antigravity" "command exited with code 137" ""
  check (killed == "[orb:harness_exited] antigravity exited with code 137" &&
      classifyTransientTurnFailureText? killed == some .harnessExited &&
      classifyTransientTurnFailureText? (remoteExitError "antigravity"
        "command exited with code 137: killed by cgroup OOM limit" "") == some .harnessExited &&
      (classifyTransientTurnFailureText? (remoteExitError "antigravity" "command exited with code 1" "")).isNone &&
      (classifyTransientTurnFailureText? (remoteExitError "codex" "command exited with code 137" "")).isNone)
    s!"a harness killed by SIGKILL is recoverable, an ordinary failure is not: {killed}"
  check (remoteExitError "pi" "job timed out" jobLog == "job timed out") "other node errors are kept"
  let longLog := String.intercalate "\n" ((List.range 50).map fun i => (s!"line {i} ").pushn 'x' 200)
  check ((remoteExitError "codex" "command exited with code 2" longLog).length < 500) "the tail is bounded"
  let relayUrl := OrbCore.AccountVpnRelay.proxyUrl "secret-key" 10855 "antigravity" "acct-1" "10.88.0.1" "socks5h"
  check (relayUrl.isSome && ((relayUrl.getD "").startsWith "socks5h://") &&
    ((relayUrl.getD "").splitOn "@10.88.0.1:10855").length == 2)
    "mesh AirVPN relay URL uses socks5h and configured mesh host"
  -- Fail-closed checks for native Antigravity VPN proxy env resolution and Grok direct fallback guard.
  IO.FS.withTempDir fun tmpDir => do
    let root := tmpDir.toString
    let store ← IO.ofExcept (← OrbCore.Store.openCoreStore root)
    try
      let baseSup ← newRemoteJobSupervisor "fixture-jwt-secret" false none
      -- Direct account returns empty proxy env array.
      let directEnvs ← IO.ofExcept (← resolveAntigravityVpnProxyEnvs store baseSup (some "agy-direct") "https://core.invalid")
      check directEnvs.isEmpty "Direct Antigravity account produces no VPN proxy env vars"
      -- VPN-routed Antigravity account must fail closed when coordinator/pool is missing.
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set store.missionsDb "agy-vpn" (some "NL"))
      let noPool ← resolveAntigravityVpnProxyEnvs store baseSup (some "agy-vpn") "https://core.invalid"
      check (match noPool with | .error "antigravity_vpn_coordinator_unavailable" => true | _ => false)
        "VPN Antigravity account fails closed without coordinator pool"
      -- VPN-routed Antigravity account must fail closed when pool cannot verify a tunnel.
      let pool ← Std.Mutex.new ({} : OrbCore.AccountVpnPool.PoolState)
      let supWithPool := { baseSup with vpnPool? := some pool, vpnCoordinatorDir := root }
      let noProfile ← resolveAntigravityVpnProxyEnvs store supWithPool (some "agy-vpn") "https://core.invalid"
      check (match noProfile with | .error e => e.startsWith "antigravity_vpn_unavailable:" | _ => false)
        "VPN Antigravity account fails closed when tunnel cannot be verified"
      -- Only a refusal that clears by itself sends account selection to the next account.
      let vpnBlocked ← antigravityVpnBlocked store supWithPool "agy-vpn"
      let directBlocked ← antigravityVpnBlocked store supWithPool "agy-direct"
      check (!vpnBlocked && !directBlocked)
        "a route that needs an operator, and a Direct account, never divert account selection"
      let retrySecs := OrbCore.AccountVpnPool.transientRetrySecs?
      check ((retrySecs "airvpn_device_in_use").isSome && (retrySecs "vpn_coordinator_busy").isSome &&
          (retrySecs "vpn_exit_in_use").isSome && (retrySecs "vpn_no_compatible_profile").isNone &&
          (retrySecs "airvpn_session_limit").isNone)
        "only refusals that clear by themselves carry a retry time"
      -- Which harness a route stops is the launch admission matrix (`LaunchAdmissionTests`); here,
      -- that Core reads routes into it: a route left on an unlisted account still counts.
      IO.ofExcept (← OrbCore.Store.upsertAIProvider store {
        id := "xai-vpn-1", name := "xAI VPN", providerType := "xai", apiKey := "fixture-only"
      })
      check ((← vpnBlocksOwnLogin? store root "grok").toOption == some false) "Direct xAI account allows Grok's own login"
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set store.missionsDb "xai-vpn-1" (some "NL"))
      check ((← vpnBlocksOwnLogin? store root "grok").toOption == some true &&
          (← vpnBlocksOwnLogin? store root "claudecode").toOption == some false)
        "a stored xAI route reaches the decision as that account's"
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set store.missionsDb "xai-vpn-1" none)
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set store.missionsDb "unlisted-acct" (some "NL"))
      check ((← vpnBlocksOwnLogin? store root "opencode").toOption == some true &&
          (← vpnBlocksOwnLogin? store root "grok").toOption == some false)
        "a route on an unlisted account stops OpenCode only"
      IO.ofExcept (← OrbCore.AccountVpnRoutes.set store.missionsDb "unlisted-acct" none)
    finally
      OrbCore.Store.closeCoreStore store

end OrbCore.HarnessProxyTests
