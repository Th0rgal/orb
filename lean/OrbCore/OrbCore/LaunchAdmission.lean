import Orb.LaunchAdmission
import OrbCore.Proxy

/-!
# Launch admission, Core side (`docs/spec-cards/launch-admission.md`)

`Orb.LaunchAdmission` decides how a turn reaches its models when it is launched. A turn routed
through Core's router is then admitted per request here: `admitRequest` is what
`Control.handleProxyRequest` runs on every `/v1` request. `admitLaunch` chains the two the way a
turn meets them, launch then first request, and is what the launch admission matrix
(`shared/orb-spec/fixtures/launch-admission.json`, `LaunchAdmissionTests`) checks.
-/
namespace OrbCore.LaunchAdmission

open Orb.LaunchAdmission
open OrbCore.Proxy

/-- The refusal for a request whose model has subscription targets the owner may use but none
    left after the cyber-access policy: the request needed Daybreak/CVP and no marked account
    serves it (`no_cyber_access_account`, also when no account is marked at all), or an ordinary
    request found only accounts kept for marked requests (`only_reserved_accounts`). -/
def proxyAccountRefusal? (prefsChain activeChain : RoutingChain) (need? : Option String) :
    Option String :=
  if !prefsChain.targets.isEmpty && activeChain.targets.isEmpty then
    some (if need?.isSome then "no_cyber_access_account" else "only_reserved_accounts")
  else none

/-- Per-request admission on Core's router: the chain the request walks, or the refusal code.
    `chain` is the model's chain after the owner's provider preferences; `caps` and `reserved`
    are the recorded cyber access (`Cyber.accountAccessPairs`, `Cyber.reservedAccountIds`). -/
def admitRequest (chain : RoutingChain) (caps : Array (String × String)) (reserved : Array String)
    (need? : Option String) : Except String RoutingChain :=
  let active := applyCyberAccountPolicy chain caps need? reserved
  match proxyAccountRefusal? chain active need? with
  | some code => .error code
  | none => .ok active

/-- Everything a launch and its first request are decided from. -/
structure Facts where
  placement : Placement
  harness : String
  /-- Core: router bound. Node: Core's public proxy URL set. This computer: on Core accounts. -/
  router : Bool
  /-- Core's accounts in priority order. -/
  accounts : Array Account
  /-- Accounts whose VPN route cannot be had now, with the pool's reason (`vpn_exit_in_use`). -/
  exitUnavailable : Array (String × String) := #[]
  /-- An admin node turn can reach a VPN-routed account's exit (mesh relay configured). -/
  nodeAllowsVpn : Bool := true
  /-- The requested model's chain after the owner's preferences. -/
  chain : RoutingChain
  caps : Array (String × String) := #[]
  reserved : Array String := #[]
  /-- `Cyber.requiredAccountAccess?` of the requested model. -/
  need? : Option String := none

/-- The launch decision followed by the first request's, with every account usable (quota is
    not an axis of the matrix). Antigravity on a node is modelled on the admin node path; with no
    candidate account the node turn would go to the native subscription path, which the matrix
    does not cover. -/
def admitLaunch (f : Facts) : Except String Route := Id.run do
  let exitReason? := fun (a : Account) =>
    if a.vpn then (f.exitUnavailable.find? (·.1 == a.id)).map Prod.snd else none
  let usable : Account → Id Bool := fun _ => pure true
  let blocked : Account → Id Bool := fun a => pure (exitReason? a).isSome
  let h := normalizeHarness f.harness
  let launched : Except String Route ←
    if h == "antigravity" && f.placement == .client && f.router then
      antigravityClientRoute f.accounts usable blocked
    else if h == "antigravity" && f.placement == .core then
      antigravityHostRoute f.accounts usable blocked
    else if h == "antigravity" && f.placement == .remote then do
      match ← chooseAccount (antigravityNodeCandidates f.accounts f.nodeAllowsVpn) (·.hasLogin) usable blocked with
      | some a => pure (.ok (.account a.id))
      | none => pure (.error "native_subscription_disabled")
    else pure (harnessRoute f.placement h f.router f.accounts)
  match launched with
  | .error e => return .error e
  | .ok (.account id) =>
    match (f.accounts.find? (·.id == id)).bind exitReason? with
    | some reason => return .error (vpnExitRefusal reason)
    | none => return .ok (.account id)
  | .ok .router => return (admitRequest f.chain f.caps f.reserved f.need?).map (fun _ => .router)
  | .ok .ownLogin => return .ok .ownLogin

end OrbCore.LaunchAdmission
