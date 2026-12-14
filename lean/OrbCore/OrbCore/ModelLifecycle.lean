/-
  OrbCore.ModelLifecycle: Shared model lifecycle annotations (`recommended`, `superseded_by`,
  `generation_status`) for `get_capabilities` and non-blocking `SUPERSEDED_MODEL` warnings for
  `start_mission` / `consult_model` (`0 import Lean`, `0 sorryAx`).
-/
import OrbBin.Json
import OrbCore.ProxyModelRouting

namespace OrbCore.ModelLifecycle
open OrbBin.Json

-- Lake does not track `include_str` inputs, so a cached `.olean` can keep stale rules.
-- Checked by scripts/test_ci_plan.py.
-- modelSuccessors.json sha256: c9e3f5dfd25472fb
private def rawCatalogRules : String := include_str "../../../orb/src/modelSuccessors.json"

def catalogRules : JVal :=
  (OrbBin.Json.parse rawCatalogRules).toOption.getD (.obj #[])

def harnessProvider? (backend : String) : Option String :=
  (catalogRules.fieldOrNull "harnessProvider").fieldStr? backend

def directRuleSuccessor? (provider bare : String) : Option String :=
  ((catalogRules.fieldOrNull "modelSuccessors").fieldOrNull provider).fieldStr? bare

private def providerRecommendedList (provider : String) : Array String :=
  (((catalogRules.fieldOrNull "recommendedModels").fieldArr? provider).getD #[]).filterMap JVal.asStr?

private def providerSuccessorTargets (provider : String) : Array String :=
  match ((catalogRules.fieldOrNull "modelSuccessors").fieldOrNull provider).asObj? with
  | some kvs => kvs.filterMap (fun (_, v) => v.asStr?)
  | none => #[]

/-- Resolve `(provider, namespacePrefix, bareModelId)` for a `(backend, modelId)` pair using
    the same namespace rules as `orb/src/api.ts` (`availableModelSuccessor`).
    Routing chains (`builtin/*`) and unmapped harnesses return `none`. -/
def resolveModelProvider? (backend modelId : String) : Option (String × String × String) :=
  let mid := modelId.trimAscii.toString
  if mid.isEmpty || mid.startsWith "builtin/" then none
  else
    match mid.splitOn "/" with
    | ns :: rest@(_ :: _) =>
      let bare := String.intercalate "/" rest
      if ns.isEmpty || bare.isEmpty then none
      else if backend == "opencode" || backend == "pi" then
        some (ns, ns ++ "/", bare)
      else
        match harnessProvider? backend with
        | some hp => if hp == ns then some (hp, ns ++ "/", bare) else none
        | none => none
    | _ =>
      if backend == "opencode" || backend == "pi" then none
      else
        match harnessProvider? backend with
        | some hp => some (hp, "", mid)
        | none => none

/-- Fast O(1) pure check so `start_mission` / `consult_model` skips catalog/health queries
    whenever the selected model has no successor rule. -/
def hasCandidateSuccessor (backend modelId : String) : Bool :=
  match resolveModelProvider? backend modelId with
  | some (provider, _, bare) => (directRuleSuccessor? provider bare).isSome
  | none => false

/-- True when `modelId` is itself a successor target in `modelSuccessors`, used by
    `mcpModelsCatalog` to retain lifecycle entries for successor targets beyond `perHarness`. -/
def isKnownSuccessorTarget (backend modelId : String) : Bool :=
  match resolveModelProvider? backend modelId with
  | some (provider, _, bare) => (providerSuccessorTargets provider).contains bare
  | none => false

private def isAccountRowBlocked (acc : JVal) : Bool :=
  let needsSignIn := (acc.fieldBool? "needs_sign_in").getD false
  let st := ((acc.fieldStr? "state").getD "").trimAscii.toString.toLower
  let cooldown := (acc.fieldNat? "cooldown_secs_remaining").getD 0
  let quotaZero := acc.fieldNat? "remaining_quota_pct" == some 0
  needsSignIn ||
  st == "disabled" || st == "disabled_by_provider" || st == "auth_failed" || st == "quota_exhausted" ||
  cooldown > 0 || quotaZero

/-- True when `accounts` does not prove `targetBare` under `provider` blocked.
    Checks model-scoped pool accounts (`cliproxyapi:<provider>:<model>`) first when present,
    then provider-level accounts. When no health rows exist for `provider` (e.g. native CLI
    login or unit-test catalog), catalog presence governs (`true`). -/
def isTargetAccountUsable (accounts : Array JVal) (provider targetBare : String) : Bool :=
  let poolId := s!"cliproxyapi:{provider.toLower}:{targetBare.toLower}"
  let modelScoped := accounts.filter fun a =>
    ((a.fieldStr? "account_id").getD "").toLower == poolId
  if !modelScoped.isEmpty then
    modelScoped.any (!isAccountRowBlocked ·)
  else
    let provScoped := accounts.filter fun a =>
      ((a.fieldStr? "provider").getD "").toLower == provider.toLower
    if provScoped.isEmpty then true
    else provScoped.any (!isAccountRowBlocked ·)

/-- Follow `modelSuccessors` transitively (bounded by `maxHops`) and return the newest
    successor offered in the caller's catalog for `backend` whose provider/account pool
    is usable, formatted in `modelId`'s namespace. -/
def resolveSuccessor?
    (backend modelId : String)
    (isOffered : String → Bool)
    (accounts : Array JVal := #[])
    (maxHops : Nat := 8) : Option String := Id.run do
  let some (provider, nsPrefix, startBare) := resolveModelProvider? backend modelId
    | return none
  let routedHarness := backend == "opencode" || backend == "pi"
  let mut cur := startBare
  let mut best? : Option String := none
  for _ in [0:maxHops] do
    let some nextBare := directRuleSuccessor? provider cur
      | break
    if nextBare == cur then break
    let catalogId := if routedHarness then nsPrefix ++ nextBare else nextBare
    let outId := nsPrefix ++ nextBare
    if (isOffered catalogId || (!nsPrefix.isEmpty && isOffered outId)) &&
        isTargetAccountUsable accounts provider nextBare then
      best? := some outId
    cur := nextBare
  return best?

def isRecommended
    (backend modelId : String)
    (supersededBy? : Option String)
    (accounts : Array JVal := #[]) : Bool :=
  if supersededBy?.isSome then false
  else
    match resolveModelProvider? backend modelId with
    | some (provider, _, bare) =>
      (providerRecommendedList provider).contains bare &&
      isTargetAccountUsable accounts provider bare
    | none => false

def lifecycleEntryJson (recommended : Bool) (supersededBy? : Option String) : JVal :=
  .obj #[
    ("recommended", .bool recommended),
    ("superseded_by", match supersededBy? with | some s => .str s | none => .null),
    ("generation_status", .str (if supersededBy?.isSome then "superseded" else "current"))
  ]

/-- Build the non-blocking `SUPERSEDED_MODEL` warning object for `start_mission` or
    `consult_model` when `routedModel` has an available, usable successor in `capModels`. -/
def supersededWarningJson?
    (isConsult : Bool)
    (backend rawSelected routedModel : String)
    (capModels : JVal) : Option JVal := do
  let selected := rawSelected.trimAscii.toString
  if selected.isEmpty then none
  let harnessesObj := capModels.fieldOrNull "harnesses"
  let some harnessArr := harnessesObj.fieldArr? backend
    | none
  let listedIds := harnessArr.filterMap JVal.asStr?
  let isTruncated := ((capModels.fieldOrNull "truncated").fieldNat? backend).getD 0 > 0
  let lifecycleObj := capModels.fieldOrNull "lifecycle"
  let accounts := (capModels.fieldArr? "accounts").getD #[]
  let isOffered : String → Bool := fun candId =>
    listedIds.contains candId || (isTruncated && (lifecycleObj.field? candId).isSome)
  let succId ← resolveSuccessor? backend routedModel isOffered accounts
  let recommendedOut :=
    if isConsult && !(selected.contains '/') then
      match resolveModelProvider? backend succId with
      | some (_, _, bareSucc) =>
        if OrbCore.ProxyModelRouting.consultModel? bareSucc == some succId then bareSucc
        else succId
      | none => succId
    else succId
  return .obj #[
    ("warning", .str "SUPERSEDED_MODEL"),
    ("selected", .str selected),
    ("recommended", .str recommendedOut),
    ("reason", .str "Newer stable generation available")
  ]

end OrbCore.ModelLifecycle
