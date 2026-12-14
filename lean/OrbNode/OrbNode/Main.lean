/-
  OrbNode.Main: `sandboxed-node` Native Lean 4 Worker Daemon Entrypoint
  - `(no args)`: Optional dial-out enrollment (`OrbNode.Dial`) + `:3088` HTTP/1.1 worker daemon.
  - `reload [--unit NAME]`: Validates `sandboxed-node*` unit name and invokes `systemctl reload`.
  - `--sandboxed-scope-exec-cleared-env <KEY...> -- <program> <args...>`: Cleared-env scope trampoline.
  - `opencode-acp [--model M] [--effort E] [--session S] [--plan]`: one OpenCode turn over ACP,
    prompt on stdin, streamed `session/update` lines on stdout (`--probe` checks support).
-/
import OrbNode.Posix
import OrbNode.AutoUpdate
import OrbNode.Store
import OrbNode.Dial
import OrbNode.Runner
import OrbNode.PiRpc
import OrbNode.Server
import OrbBin.ClaudeControl

namespace OrbNode.Main

open OrbNode.Store
open OrbNode.Runner
open OrbNode.Server

private def isAllowedUnitChar (c : Char) : Bool :=
  c.isAlphanum || c == '-' || c == '_' || c == '@' || c == '.'

def validateReloadUnit (name : String) : Bool :=
  !name.isEmpty && name.startsWith "sandboxed-node" && name.toList.all isAllowedUnitChar

private def parseReloadArgs : List String → Option String
  | [] => some "sandboxed-node"
  | ["--unit", u] => if validateReloadUnit u then some u else none
  | [arg] =>
    if arg.startsWith "--unit=" then
      let u := (arg.drop 7).toString
      if validateReloadUnit u then some u else none
    else none
  | _ => none

private def runClearedEnvTrampoline (rest : List String) : IO UInt32 := do
  let rec splitDashDash (acc : Array String) : List String → Option (Array String × List String)
    | [] => none
    | "--" :: cmd => some (acc, cmd)
    | k :: ks => splitDashDash (acc.push k) ks
  let some (keepKeys, prog :: progArgs) := splitDashDash #[] rest
    | IO.eprintln "invalid --sandboxed-scope-exec-cleared-env arguments"; return 2
  let mut envArgs : Array String := #["-i"]
  for k in keepKeys do
    if let some v ← IO.getEnv k then
      envArgs := envArgs.push s!"{k}={v}"
  envArgs := envArgs.push prog
  for a in progArgs do
    envArgs := envArgs.push a
  match ← (IO.Process.spawn {
    cmd := "env"
    args := envArgs
  }).toBaseIO with
  | .ok child => child.wait
  | .error e =>
    IO.eprintln s!"failed to exec {prog}: {e}"
    return 127

/-- Parse `opencode-acp` flags into a turn (prompt filled in later). -/
def parseOpenCodeAcpArgs (cwd : String) : List String → Option OrbBin.ClaudeControl.OpenCodeAcpTurn
  | [] => some { cwd := cwd, prompt := "" }
  | "--plan" :: rest => (parseOpenCodeAcpArgs cwd rest).map ({ · with plan := true })
  | "--model" :: v :: rest => (parseOpenCodeAcpArgs cwd rest).map ({ · with model? := some v })
  | "--effort" :: v :: rest => (parseOpenCodeAcpArgs cwd rest).map ({ · with effort? := some v })
  | "--session" :: v :: rest => (parseOpenCodeAcpArgs cwd rest).map ({ · with sessionId? := some v })
  | _ => none

private def runOpenCodeAcp (rest : List String) : IO UInt32 := do
  if rest == ["--probe"] then
    IO.println "opencode-acp 1"
    return 0
  let cwd := (← IO.currentDir).toString
  let some turn := parseOpenCodeAcpArgs cwd rest
    | IO.eprintln "usage: sandboxed-node opencode-acp [--model M] [--effort E] [--session S] [--plan] < prompt"; return 2
  let prompt ← (← IO.getStdin).readToEnd
  let env := (← OrbBin.PosixExt.currentEnvPairs).map fun (k, v) => s!"{k}={v}"
  let out ← IO.getStdout
  OrbBin.ClaudeControl.runOpenCodeAcpTurn "opencode" env { turn with prompt := prompt }
    (fun ln => do out.putStrLn ln; out.flush)

private def runPiRpc (rest : List String) : IO UInt32 := do
  if rest == ["--probe"] then
    IO.println "pi-rpc 1"
    return 0
  let cwd := (← IO.currentDir).toString
  let some cfg0 := OrbNode.PiRpc.parsePiRpcArgs cwd rest
    | IO.eprintln "usage: sandboxed-node pi-rpc [--model M] [--provider P] [--switch-model M] [--effort E] [--session PATH] [--extension PATH] [--plan] [--readonly] [--bin PATH] < prompt"; return 2
  let prompt ← (← IO.getStdin).readToEnd
  let binPath ←
    if cfg0.binPath != "pi" then pure cfg0.binPath
    else pure (((← IO.getEnv "ORB_PI_BIN").map (·.trimAscii.toString) |>.filter (!·.isEmpty)).getD "pi")
  let envPairs ← OrbBin.PosixExt.currentEnvPairs
  let out ← IO.getStdout
  OrbNode.PiRpc.runPiRpcTurn { cfg0 with prompt := prompt, binPath := binPath } envPairs
    (fun ln => do out.putStrLn ln; out.flush)

def runCli (args : List String) : IO UInt32 := do
  match args with
  | "opencode-acp" :: rest =>
    runOpenCodeAcp rest
  | "pi-rpc" :: rest =>
    runPiRpc rest
  -- Older nodes answer this capability request with only their version,
  -- never starting a second daemon or claiming a successful probe.
  | ["--version", "--codex-probe", root] =>
    match ← OrbNode.AutoUpdate.probeCodexVendor root with
    | .error e => IO.eprintln e; return 1
    | .ok (_, digest) => IO.println s!"orb-codex-probe-v2 {digest}"; return 0
  | ["--preflight-startup"] =>
    -- Exercise the read-only initialization path before the first boot
    -- attempt. Never enter enrollment, rollback, ledger or server startup.
    discard <| resolveNodeBuildSha
    discard <| loadConfigFromEnv
    return 0
  | "--version" :: _ | "-V" :: _ =>
    let sha ← resolveNodeBuildSha
    if sha.isEmpty then
      IO.println "sandboxed-node 1.3.0-lean4"
    else
      IO.println s!"sandboxed-node 1.3.0-lean4 ({sha})"
    return 0
  | "reload" :: rest =>
    let some unitBase := parseReloadArgs rest
      | IO.eprintln "invalid reload unit (must start with sandboxed-node)"; return 2
    let unitFull := if unitBase.endsWith ".service" then unitBase else s!"{unitBase}.service"
    let child ← IO.Process.spawn { cmd := "systemctl", args := #["reload", unitFull] }
    let code ← child.wait
    if code == 0 then
      IO.println s!"reloaded {unitFull} (running jobs are not restarted)"
    return code
  | "--sandboxed-scope-exec-cleared-env" :: rest =>
    runClearedEnvTrampoline rest
  | _ =>
    let mut cfg ← loadConfigFromEnv
    let uid ← OrbNode.Posix.geteuid
    if uid == 0 && !cfg.allowRoot then
      IO.eprintln "refusing to run sandboxed-node as UID 0 without SANDBOXED_NODE_ALLOW_ROOT=1"
      return 1
    if cfg.autoUpdateEnabled && !cfg.autoUpdateStateDir.isEmpty then
      match ← OrbNode.AutoUpdate.handleStartupUpdateCheck cfg.autoUpdateStateDir with
      | .trampoline stagedPath =>
        OrbNode.Posix.installSignals
        match ← (IO.Process.spawn { cmd := stagedPath, args := args.toArray }).toBaseIO with
        | .ok child =>
          let pid : Int64 := Int64.ofNat child.pid.toNat
          while true do
            let sigs ← OrbNode.Posix.pollSignals
            if (sigs &&& 1) != 0 then
              let _ ← OrbBin.PosixExt.killSig pid 15
            if (sigs &&& 2) != 0 then
              let _ ← OrbBin.PosixExt.killSig pid 1
            if let some rc ← child.tryWait then
              return rc
            IO.sleep 100
          return 0
        | .error e =>
          IO.eprintln s!"failed to spawn staged sandboxed-node at {stagedPath} ({e}); falling back to base binary"
      | .rolledBack reason =>
        IO.eprintln s!"[sandboxed-node] recovered from failed update on startup ({reason})"
      | .normal => pure ()
    let dialCred? ← match ← OrbNode.Dial.enrollFromEnv with
      | .ok c? => pure c?
      | .error err =>
        IO.eprintln s!"dial-out enrollment failed: {err}"
        return 1
    if let some cred := dialCred? then
      -- Dial-out enrollment (`SANDBOXED_NODE_DIAL_CORE_URL` + `SANDBOXED_NODE_MANAGED_ID`) always
      -- enrolls an ephemeral single-tenant managed guest (`orbnode` with `NoNewPrivileges=true`
      -- and no `orb-privd` socket); static/colocated multi-tenant workers never use dial-out.
      cfg := {
        cfg with
        token := cred.nodeToken
        nodeId := if cred.nodeId.isEmpty then cfg.nodeId else cred.nodeId
        managedSandbox := true
      }
    if cfg.token.isEmpty then
      IO.eprintln "SANDBOXED_NODE_TOKEN is required"
      return 1
    match ← openLedger cfg.workDir with
    | .error msg =>
      IO.eprintln s!"failed to open OrbNode ledger: {msg}"
      return 1
    | .ok ledger =>
      let key := "native-owner/reservation"
      let mut ledger := ledger
      if let some old := ledger.store.kv[key]? then
        unless cfg.dedicatedOwner?.any (fun owner => !owner.isEmpty && old == owner.toUTF8) do
          IO.eprintln "dedicated owner binding missing or changed"
          return 1
      else if let some owner := cfg.dedicatedOwner? then
        if owner.isEmpty || !ledger.jobs.isEmpty then
          IO.eprintln "dedicated owner reservation requires an owner and a fresh job ledger"
          return 1
        let .ok store ← LeanSys.Store.putString ledger.store key owner
          | do IO.eprintln "failed to persist dedicated owner reservation"; return 1
        ledger := { ledger with store }
      reapPreviousScopesOnStart cfg
      let rt : NodeRuntime := { cfg := cfg, ledger := ledger }
      runServerLoop rt dialCred?

def main (args : List String) : IO UInt32 :=
  runCli args

end OrbNode.Main
