/-
  OrbCore.CliMain: Production entrypoint for `orb-core` (`0 import Lean`, `0 sorryAx`).
  Supports:
  - `orb-core` (default HTTP/WS Core server on `$HOST:$PORT`)
  - `orb-core deploy --service <unit>` (validated systemd unit deployment)
  - `orb-core attackcompute-preflight` (operator-only aggregate read check, no rentals)
  - `orb-core managed-inspect <id>...` (read-only: Core row beside provider-side state)
  - `orb-core seal-provider <boat|leanci|colab|--all> [--data-root DIR]` (operator vault-to-Core key sealing)
  - `orb-core --harness-contract-tests` (9 CLI/SSE/ACP parser contract tests)
  - `orb-core --version` / `-V`
-/
import OrbCore.Control
import OrbCore.Managed
import OrbCore.Harness
import OrbCore.Store
import OrbCore.R7Core
import OrbCore.ManagedProviderSealing
import OrbCore.ManagedAttackTransport
import OrbCore.ManagedAttackBootstrap
import OrbCore.ManagedAttackTunnel
import OrbCore.ManagedAttackRelay
import OrbCore.LocalOperator
import OrbCore.SettingsCli
import OrbCore.MissionMoveRecovery

namespace OrbCore.CliMain

open OrbCore.Control
open OrbCore.Managed
open OrbCore.Harness
open OrbCore.Store
open OrbCore.R7Core

private def findFlagVal? (args : List String) (flag : String) : Option String :=
  match args with
  | [] => none
  | a :: rest =>
    if a == flag then rest.head?
    else if a.startsWith (flag ++ "=") then some (a.drop (flag.length + 1)).toString
    else findFlagVal? rest flag

def runDeploySubcommand (args : List String) : IO UInt32 := do
  let rawUnit := (findFlagVal? args "--service").getD "orb-core"
  match validateDeployServiceUnit rawUnit with
  | .error e =>
    IO.eprintln s!"[orb-core deploy] ERROR: {e}"
    return 1
  | .ok unitName =>
    let dryRun := args.contains "--dry-run"
    let forceFlag := args.contains "--force"
    let cfg ← loadConfigFromEnv
    let normWork := cfg.workingDir.trimAscii.toString
    let dataRoot :=
      if normWork.endsWith "/.sandboxed-sh" || normWork == ".sandboxed-sh" then normWork
      else s!"{normWork}/.sandboxed-sh"
    let nowSec ← coreEpochSec
    match ← openCoreStore dataRoot with
    | .error e =>
      IO.eprintln s!"[orb-core deploy] store open failed: {e}"
      return 1
    | .ok st =>
      let leaseTok := (findFlagVal? args "--lease").getD ""
      if leaseTok.isEmpty then
        IO.eprintln "[orb-core deploy] ERROR: --lease is required"
        closeCoreStore st
        return 1
      let some lease ← lookupPrivilegeLease? st leaseTok
        | do
          IO.eprintln "[orb-core deploy] ERROR: unknown lease"
          closeCoreStore st
          return 1
      let obs ← observeDeployLive st unitName forceFlag dryRun true (some lease) nowSec
      let reobserveLive : IO DeployObservation := do
        let liveSec ← coreEpochSec
        let liveLease? ← lookupPrivilegeLease? st leaseTok
        observeDeployLive st unitName forceFlag dryRun true liveLease? liveSec
      let res ← runGuardedDeploy st obs reobserveLive dryRun s!"{nowSec}" none
      closeCoreStore st
      match res with
      | .error e =>
        IO.eprintln s!"[orb-core deploy] {e}"
        return 1
      | .ok rcpt =>
        if rcpt.verdict != "admitted" && rcpt.verdict != "dry_run_admitted" then
          IO.eprintln s!"[orb-core deploy] rejected ({rcpt.verdict})"
          return 1
        let drStr := if dryRun then "\"dry_run\":true," else ""
        IO.println s!"\{\"ok\":true,{drStr}\"unit\":\"{unitName}\",\"verdict\":\"{rcpt.verdict}\"}"
        return 0

/-- `orb-core managed-inspect <id|managed-<id>|unique-prefix>...`: read-only. Prints one JSON
    line per machine with Core's row and the provider's own state. Run it as the service user
    with the service environment so the same data root and sealed provider key are used. -/
def runManagedInspectSubcommand (ids : List String) : IO UInt32 := do
  if ids.isEmpty then
    IO.eprintln "usage: orb-core managed-inspect <machine-id>..."
    return 2
  let cfg ← loadConfigFromEnv
  let normWork := cfg.workingDir.trimAscii.toString
  let dataRoot :=
    if normWork.endsWith "/.sandboxed-sh" || normWork == ".sandboxed-sh" then normWork
    else s!"{normWork}/.sandboxed-sh"
  if !(← (System.FilePath.mk s!"{dataRoot}/managed_compute.db").pathExists) then
    IO.eprintln "[orb-core managed-inspect] managed_compute.db not found under the configured WORKING_DIR"
    return 1
  let .ok mc ← openManagedComputeStore s!"{dataRoot}/managed_compute.db"
    | do IO.eprintln "[orb-core managed-inspect] managed store open failed"; return 1
  let now ← coreEpochSec
  for id in ids do
    let row ← OrbCore.ManagedTtl.inspectMachine mc
      (OrbCore.RemoteFleetAndRelay.resolveManagedProvider dataRoot) id now
    IO.println (OrbBin.Json.renderCompact row)
  closeManagedComputeStore mc
  return 0

/-- Local operator sealing. Authority is filesystem ownership of Core's data
    root by the invoking user, never an HTTP login: dev-mode sessions, fallback
    signing keys and mission credentials do not exist on this path. A process
    carrying a mission identity is refused. The key travels vault -> Core's
    sealed file only; nothing but the provider name is printed. -/
def runSealProviderSubcommand (args : List String) : IO UInt32 := do
  let some (provider, root?) := (match args with
    | [provider] => some (provider, none)
    | [provider, "--data-root", root] => if root.isEmpty || root.startsWith "-" then none else some (provider, some root)
    | _ => none)
    | do IO.eprintln "usage: orb-core seal-provider <boat|leanci|colab|--all> [--data-root DIR]"; return 2
  let cfg ← loadConfigFromEnv
  let normWork := cfg.workingDir.trimAscii.toString
  let dataRoot := root?.getD (
    if normWork.endsWith "/.sandboxed-sh" || normWork == ".sandboxed-sh" then normWork
    else s!"{normWork}/.sandboxed-sh")
  let ownsDataRoot ← OrbCore.LocalOperator.ownsRoot dataRoot
  let missionIdentity ← OrbCore.LocalOperator.isMission
  if provider == "--all" then
    match ← OrbCore.ManagedProviderSealing.sealConfigured dataRoot ownsDataRoot missionIdentity false
        (OrbCore.SecretAndApproval.configuredReservedComputeProviders cfg.workingDir dataRoot)
        (OrbCore.SecretAndApproval.resolveReservedComputeVaultSecret cfg.workingDir dataRoot) with
    | .ok providers =>
      IO.println (OrbBin.Json.renderCompact (.obj #[("sealed", .arr (providers.map OrbBin.Json.JVal.str))]))
      return 0
    | .error e => IO.eprintln s!"[orb-core seal-provider] {e}"; return 1
  match ← OrbCore.ManagedProviderSealing.sealReserved dataRoot provider ownsDataRoot missionIdentity false
      (OrbCore.SecretAndApproval.resolveReservedComputeSecret cfg.workingDir dataRoot) with
  | .ok () =>
    IO.println s!"\{\"provider\":\"{provider}\",\"sealed\":true}"
    return 0
  | .error e =>
    IO.eprintln s!"[orb-core seal-provider] {e} (data root {dataRoot})"
    return 1

/-- Internal qualification binding only. No CLI command or mission route.
    The service must supply its trusted tenant, journal and worker monitor. -/
def bindAttackQualification (db : OrbCore.Store.SqliteDb) (tenant : String)
    (observe : String → IO (Option OrbCore.ManagedAttackLease.Activity)) :
    IO (Option OrbCore.ManagedAttackTransport.Qualification) := do
  let cfg ← loadConfigFromEnv
  let work := cfg.workingDir.trimAscii.toString
  let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work
    else s!"{work}/.sandboxed-sh"
  let owner ← OrbCore.LocalOperator.ownsRoot root
  let mission ← OrbCore.LocalOperator.isMission
  OrbCore.ManagedAttackTransport.qualification owner mission false
    (OrbCore.SecretAndApproval.resolveReservedComputeVaultSecret cfg.workingDir root)
    OrbCore.ManagedProvider.httpTransport db
    (do return (← OrbCore.Store.coreEpochSec).toNat) tenant observe

/-- Internal only. Tenant, placement and activity come from the trusted
    qualification service. No operator arguments for URLs, paths or shell. -/
def installAttackWorker (db : OrbCore.Store.SqliteDb) (tenant request nonce : String)
    (native : String → IO Bool)
    (observe : String → IO (Option OrbCore.ManagedAttackLease.Activity)) : IO Bool := do
  try
    let cfg ← loadConfigFromEnv
    let work := cfg.workingDir.trimAscii.toString
    let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work
      else s!"{work}/.sandboxed-sh"
    match ← OrbCore.LocalOperator.authorize root with
    | .error _ => return false
    | .ok _ => pure ()
    let secret : Except String String ← OrbCore.SecretAndApproval.resolveReservedComputeVaultSecret
      cfg.workingDir root OrbCore.ManagedAttackPreflight.vaultName
    let key ← match secret with
      | .ok k => pure k
      | .error _ => return false
    unless !key.isEmpty && key.all (fun (c : Char) => decide (33 ≤ c.toNat) && decide (c.toNat ≤ 126)) do
      return false
    let base := "https://app.attackcompute.ai/api/v1"
    let channel : OrbCore.ManagedAttackBootstrap.Channel := {
      http := OrbCore.ManagedProvider.httpTransport base key
      put := fun path bytes => do
        let response ← match ← OrbBin.HttpClient.sendRequest "PUT" (base ++ path)
          #[("Content-Type", "application/octet-stream"), ("Authorization", "Bearer " ++ key)]
          bytes 30000 4096 with
          | .ok r => pure r
          | .error _ => return none
        if response.status != 200 then return none
        match OrbBin.Json.parseBytes response.body with
        | .ok value => return some value
        | .error _ => return none
      load := fun name => IO.FS.withFile ("/etc/orb/leanci-bootstrap/" ++ name) .read
        fun handle => handle.read 15728641
      digest := fun bytes => pure <| LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes bytes)
      native := native
      observe := observe
      clock := do return (← OrbCore.Store.coreEpochSec).toNat
    }
    OrbCore.ManagedAttackBootstrap.install (OrbCore.Store.execParamQuery db) channel tenant request nonce
  catch _ => return false

/-- The sealed Core service owns the TLS session and consumes the entire
    initial receive buffer. Never return the bearer token to a controller. -/
def runAttackTunnel (db : OrbCore.Store.SqliteDb) (tenant request : String) (finish : Nat)
    (ready : String → IO Bool)
    (observe : String → IO (Option OrbCore.ManagedAttackLease.Activity))
    (client : LeanSys.Posix.Fd) : IO Bool := do
  try
    let cfg ← loadConfigFromEnv
    let work := cfg.workingDir.trimAscii.toString
    let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work
      else s!"{work}/.sandboxed-sh"
    match ← OrbCore.LocalOperator.authorize root with
    | .error _ => return false
    | .ok _ => pure ()
    let clock : IO Nat := do return (← OrbCore.Store.coreEpochSec).toNat
    let svc : OrbCore.ManagedAttackTunnel.Service := {
      clock := clock
      ready := ready
      observe := observe
      transfer := fun path deadline => do
        let secret : Except String String ← OrbCore.SecretAndApproval.resolveReservedComputeVaultSecret
          cfg.workingDir root OrbCore.ManagedAttackPreflight.vaultName
        let key ← match secret with
          | .ok k => pure k
          | .error _ => return false
        unless !key.isEmpty && key.all (fun (c : Char) => decide (33 ≤ c.toNat) && decide (c.toNat ≤ 126)) do
          return false
        let challenge ← match ← OrbNetLeaf.Crypto.randBytes 16 with
          | .ok b => pure b
          | .error _ => return false
        unless challenge.size == 16 && (← clock) + 8 < deadline do return false
        let (session, initial) ← match ← OrbNetLeaf.TlsHttp.openHttps11WebSocketUpgrade
          "app.attackcompute.ai" 443 path (LeanSys.WebSocket.base64Encode challenge)
          #[("Authorization", "Bearer " ++ key)] true 8000 with
          | .ok pair => pure pair
          | .error _ => return false
        try
          unless (← clock) < deadline do return false
          unless (← LeanSys.Posix.setNonBlocking client true).isOk do return false
          let link : OrbCore.ManagedAttackRelay.Link := {
            clock := clock
            mask := do
              let .ok bytes ← OrbNetLeaf.Crypto.randBytes 4 | return none
              return some bytes
            readClient := do
              match ← LeanSys.Posix.pollReadable client 0 with
              | .error .eagain => return .idle
              | .error _ => return .failed
              | .ok _ =>
                let bytes ← LeanSys.Posix.readStreamChunk client 65536
                return if bytes.isEmpty then .eof else .bytes bytes
            readServer := do
              match ← OrbNetLeaf.TlsHttp.readTlsSessionChunk session 65536 5 with
              | .chunk bytes => return .bytes bytes
              | .timeout => return .idle
              | _ => return .failed
            sendServer := OrbNetLeaf.TlsHttp.writeTlsSessionAll session
            sendClient := fun bytes offset => do
              match ← LeanSys.Posix.writeSlicePartial client ⟨bytes, offset, bytes.size - offset⟩ with
              | .ok n => return some n
              | .error .eagain => return some 0
              | .error _ => return none
          }
          OrbCore.ManagedAttackRelay.run link initial deadline
        finally
          OrbNetLeaf.TlsHttp.closeTlsSession session
    }
    OrbCore.ManagedAttackTunnel.run (OrbCore.Store.execParamQuery db) svc tenant request finish
  catch _ => return false

/-- Local-only, fixed-origin account read. No general HTTP capability is
    passed to the caller. Use the same data root and vault as seal-provider. -/
def runAttackPreflight : IO UInt32 := do
  let cfg ← loadConfigFromEnv
  let work := cfg.workingDir.trimAscii.toString
  let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work
    else s!"{work}/.sandboxed-sh"
  let owner ← OrbCore.LocalOperator.ownsRoot root
  let mission ← OrbCore.LocalOperator.isMission
  let acquire := OrbCore.ManagedAttackTransport.reads owner mission false
    (OrbCore.SecretAndApproval.resolveReservedComputeVaultSecret cfg.workingDir root)
    OrbCore.ManagedProvider.httpTransport
  match ← OrbCore.ManagedAttackPreflight.run owner mission false acquire with
  | .error code =>
    IO.eprintln code
    return 1
  | .ok summary =>
    IO.println (OrbBin.Json.renderCompact summary)
    return if OrbCore.ManagedAttackPreflight.complete summary then 0 else 1

end OrbCore.CliMain

def main (args : List String) : IO UInt32 := do
  match args with
  | ["--version"] | ["-V"] =>
    IO.println "orb-core 0.7.10"
    return 0
  | ["--harness-contract-tests"] =>
    if OrbCore.Harness.runAllHarnessContractTests then
      IO.println "{\"ok\":true,\"harness_contract_tests\":9}"
      return 0
    else
      IO.eprintln "[orb-core] FAIL: harness contract invariant check failed"
      return 1
  | "deploy" :: rest =>
    OrbCore.CliMain.runDeploySubcommand rest
  | ["attackcompute-preflight"] => OrbCore.CliMain.runAttackPreflight
  | "attackcompute-preflight" :: _ =>
    IO.eprintln "usage: orb-core attackcompute-preflight"
    return 2
  | "managed-inspect" :: rest =>
    OrbCore.CliMain.runManagedInspectSubcommand rest
  | "seal-provider" :: rest =>
    OrbCore.CliMain.runSealProviderSubcommand rest
  | "settings" :: rest =>
    let cfg ← OrbCore.Control.loadConfigFromEnv
    let work := cfg.workingDir.trimAscii.toString
    let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work else s!"{work}/.sandboxed-sh"
    OrbCore.SettingsCli.run rest root
  | _ =>
    let cfg ← OrbCore.Control.loadConfigFromEnv
    let trimmed := cfg.workingDir.trimAscii.toString.dropEndWhile (· == '/') |>.toString
    let work := if trimmed.isEmpty then "/" else trimmed
    let root := if work.endsWith "/.sandboxed-sh" || work == ".sandboxed-sh" then work else s!"{work}/.sandboxed-sh"
    OrbCore.MissionMoveRecovery.startAfterRecovery root (OrbCore.Control.runCoreServer cfg none)
