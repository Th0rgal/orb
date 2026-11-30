import Orb.AccountVpn

/-!
# Launch admission (`docs/spec-cards/launch-admission.md`)

Which way a harness turn reaches its models, or the code it is refused with, decided from what
Core knows about the accounts. Every launch path calls these functions instead of deciding
inline: Core-host turns (`Control.resolveLocalCoreHarnessSetup`), node turns
(`RemoteDispatch.prepareRemoteHarnessCommand`, `adminDirectAntigravityStaticTarget?`) and missions
on this computer on Core accounts (`OrbLocald.Rpc.coreAccountsSetup`). Requests that go through
Core's router are then admitted per request by `OrbCore.LaunchAdmission.proxyAccountRefusal?`.
The matrix in `shared/orb-spec/fixtures/launch-admission.json` checks every combination.

Refusal codes are stable: clients and tests match on them.
-/
namespace Orb.LaunchAdmission

/-- Where the harness process runs. -/
inductive Placement where
  /-- On the Core host (`launchLocalCoreMissionTurn`). -/
  | core
  /-- On a fleet or managed node. -/
  | remote
  /-- On the user's computer through `orb-locald`. -/
  | client
  deriving DecidableEq, Repr, Inhabited

def Placement.ofString? : String → Option Placement
  | "core" => some .core
  | "remote" => some .remote
  | "client" => some .client
  | _ => none

/-- One provider account as a launch sees it. `enabled` already folds in the owner's provider
    preferences; `hasLogin` is whether the account has a login file of its own (Antigravity). -/
structure Account where
  id : String
  provider : String
  vpn : Bool := false
  enabled : Bool := true
  hasLogin : Bool := true
  deriving DecidableEq, Repr, Inhabited

/-- How an admitted turn reaches its models. -/
inductive Route where
  /-- Through Core's model router with a mission proxy token. -/
  | router
  /-- With the harness's own login on the machine that runs it. -/
  | ownLogin
  /-- As this Core account, with its own login, and through its VPN exit when it has a route. -/
  | account (id : String)
  deriving DecidableEq, Repr, Inhabited

def Route.label : Route → String
  | .router => "router"
  | .ownLogin => "own_login"
  | .account id => s!"account:{id}"

def normalizeHarness (raw : String) : String :=
  let h := raw.trimAscii.toString.toLower
  if h == "claude" then "claudecode" else h

/-- Harnesses a Core-host turn points at Core's router when it is bound. -/
def coreRouterHarnesses : Array String := #["opencode", "pi", "claudecode", "codex", "grok"]

/-- Harnesses a node turn runs only through Core's router (`REMOTE_AUTH_REQUIRED` without it). -/
def remoteRouterOnlyHarnesses : Array String := #["claudecode", "opencode", "pi", "codex"]

/-- Harnesses a mission on this computer can run on Core's accounts. -/
def clientCoreAccountHarnesses : Array String := #["claudecode", "codex", "opencode"]

/-- Provider category (`Orb.AccountVpn.canonicalCategory`) whose login a harness uses when it
    runs without Core's router: Claude Code uses a Claude login, Codex a ChatGPT login, Grok an xAI
    login. `none` for harnesses that can reach any provider (OpenCode, Pi). -/
def harnessVpnCategory? (harness : String) : Option String :=
  match normalizeHarness harness with
  | "claudecode" => some "anthropic"
  | "codex" => some "openai"
  | "grok" => some "xai"
  | _ => none

/-- Whether an account the harness could reach without Core's router has a VPN route: an account
    of its category (`harnessVpnCategory?`), or any account at all for OpenCode and Pi. Running
    on its own login would then reach that provider from the host's own address. A route on an
    account of another provider never blocks it. -/
def vpnBlocksOwnLogin (harness : String) (accounts : Array Account) : Bool :=
  match harnessVpnCategory? harness with
  | some c => accounts.any fun a => a.vpn && Orb.AccountVpn.canonicalCategory a.provider == c
  | none => accounts.any (·.vpn)

/-- Admission of every harness except Antigravity (`antigravityHostRoute`,
    `antigravityNodeCandidates`). `router` means: on Core, Core's router is bound; on a node, Core's
    public proxy URL is configured; on this computer, the mission runs on Core accounts.
    `accounts` is read only when the harness would run on its own login. -/
def harnessRoute (placement : Placement) (rawHarness : String) (router : Bool)
    (accounts : Array Account) : Except String Route :=
  let h := normalizeHarness rawHarness
  match placement with
  | .client =>
    if !router then .ok .ownLogin
    else if clientCoreAccountHarnesses.contains h then .ok .router
    else .error "core_accounts_harness_unavailable"
  | .core =>
    if !coreRouterHarnesses.contains h then .ok .ownLogin
    else if router then .ok .router
    else if vpnBlocksOwnLogin h accounts then .error "local_harness_vpn_requires_router"
    else .ok .ownLogin
  | .remote =>
    if remoteRouterOnlyHarnesses.contains h then
      if router then .ok .router else .error "REMOTE_AUTH_REQUIRED"
    else if h == "grok" then
      if router then .ok .router
      else if vpnBlocksOwnLogin h accounts then .error "grok_vpn_requires_proxy_base_url"
      else .ok .ownLogin
    else .ok .ownLogin

/-- The account to run on among `candidates` (in priority order). The first one with a login that
    is `usable` (neither out of quota nor rejected) and not `blocked` (its VPN route is waiting)
    wins. `blocked` is asked in priority order and only for usable accounts, because the check
    starts the tunnel. When none qualifies: the first usable account whose route is waiting, so
    the refusal names its route; else the first candidate with a login. A waiting account never
    runs without its route: the caller still resolves the route and fails closed. -/
def chooseAccount {m : Type → Type} [Monad m] {α : Type} (candidates : Array α)
    (hasLogin : α → Bool) (usable blocked : α → m Bool) : m (Option α) := do
  let withLogin := candidates.filter hasLogin
  let mut waiting? : Option α := none
  for a in withLogin do
    if ← usable a then
      if !(← blocked a) then return some a
      if waiting?.isNone then waiting? := some a
  return waiting?.orElse (fun _ => withLogin[0]?)

/-- An unbound Antigravity turn on the Core host. With no VPN route on any Antigravity account it
    runs on the host's own login. Otherwise the host's login could be any of them reaching Google
    from Core's address, so it runs as the account `chooseAccount` picks among the enabled ones,
    or is refused when none has a login. -/
def antigravityHostRoute {m : Type → Type} [Monad m] (accounts : Array Account)
    (usable blocked : Account → m Bool) : m (Except String Route) := do
  let ag := accounts.filter (·.provider == "antigravity")
  if !ag.any (·.vpn) then return .ok .ownLogin
  match ← chooseAccount (ag.filter (·.enabled)) (·.hasLogin) usable blocked with
  | some a => return .ok (.account a.id)
  | none => return .error "antigravity_vpn_requires_account_binding"

/-- Antigravity accounts an admin node turn may run as: enabled ones, and a VPN-routed one only
    when the node can reach its exit (`allowVpn`). -/
def antigravityNodeCandidates (accounts : Array Account) (allowVpn : Bool) : Array Account :=
  accounts.filter fun a => a.provider == "antigravity" && a.enabled && (!a.vpn || allowVpn)

/-- The code a turn is refused with when its account's VPN route cannot be had (`reason` from the
    VPN pool). Reasons the pool already names for Antigravity pass through. -/
def vpnExitRefusal (reason : String) : String :=
  if reason.startsWith "antigravity_" then reason else s!"antigravity_vpn_unavailable:{reason}"

end Orb.LaunchAdmission
