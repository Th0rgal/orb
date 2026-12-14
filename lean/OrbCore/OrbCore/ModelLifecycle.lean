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

/-- Honor explicit `usable_now = false` and `"degraded"` alongside defensive terminal/cooldown/quota gates. -/
private def isAccountRowBlocked (acc : JVal) : Bool :=
  let unusable := acc.fieldBool? "usable_now" == some false
  let needsSignIn := (acc.fieldBool? "needs_sign_in").getD false
  let st := ((acc.fieldStr? "state").getD "").trimAscii.toString.toLower
  let cooldown := (acc.fieldNat? "cooldown_secs_remaining").getD 0
  let quotaZero := acc.fieldNat? "remaining_quota_pct" == some 0
  unusable || needsSignIn ||
  st == "disabled" || st == "disabled_by_provider" || st == "auth_failed" ||
  st == "quota_exhausted" || st == "degraded" ||
  cooldown > 0 || quotaZero

/-- True when `accounts` does not prove `targetBare` under `provider` unusable.
    Checks model-scoped pool accounts (`cliproxyapi:<provider>:<model>`) first when present,
    then provider-level accounts across the complete caller-visible health snapshot.
    When no health rows exist for `provider` (e.g. local CLI subscription or unit-test catalog),
    catalog presence governs (`true`). -/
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
    successor offered for `backend` whose provider/account pool is usable, formatted in
    `modelId`'s namespace. -/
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

/-- Resolve a concrete catalog option `srcOpt` (`{ value, provider_id? }`) against the complete
    pre-truncation `backendOptions` for `backend` and full `allAccounts`, enforcing exact
    `provider_id` equality (`m.provider_id === providerId`, matching `orb/src/api.ts`). -/
def resolveOptionSuccessor?
    (backend : String)
    (srcOpt : JVal)
    (backendOptions : Array JVal)
    (allAccounts : Array JVal := #[]) : Option String :=
  let modelId := (srcOpt.fieldStr? "value").getD ""
  if modelId.isEmpty then none
  else
    let srcPid? := srcOpt.fieldStr? "provider_id"
    let isOffered : String → Bool := fun candId =>
      backendOptions.any fun o =>
        o.fieldStr? "value" == some candId && o.fieldStr? "provider_id" == srcPid?
    resolveSuccessor? backend modelId isOffered allAccounts

/-- Resolve a caller-supplied `routedModel` against full `backendOptions` and `allAccounts`.
    - When `routedModel` appears in `backendOptions` (one or more provider instances), requires an
      available successor with matching `provider_id` (`cand.provider_id == src.provider_id`).
    - When `routedModel` is an unlisted legacy ID (e.g. `consult_model(model="gpt-6.2-astra")` where
      only `openai/gpt-6.3-astra` remains in `opencodeModels`), accepts an un-scoped (`provider_id = none`)
      successor offered in `backendOptions`. -/
def resolveBackendModelSuccessor?
    (backend routedModel : String)
    (backendOptions : Array JVal)
    (allAccounts : Array JVal := #[]) : Option String :=
  let routedHarness := backend == "opencode" || backend == "pi"
  let lookupKey :=
    if routedHarness then routedModel
    else
      match resolveModelProvider? backend routedModel with
      | some (_, _, bare) => bare
      | none => routedModel
  let matchingSrcs := backendOptions.filter fun o =>
    let v := (o.fieldStr? "value").getD ""
    v == routedModel || (!routedHarness && v == lookupKey)
  if !matchingSrcs.isEmpty then
    let isOffered : String → Bool := fun candId =>
      matchingSrcs.any fun srcOpt =>
        let srcPid? := srcOpt.fieldStr? "provider_id"
        backendOptions.any fun o =>
          o.fieldStr? "value" == some candId && o.fieldStr? "provider_id" == srcPid?
    resolveSuccessor? backend routedModel isOffered allAccounts
  else
    let isOffered : String → Bool := fun candId =>
      backendOptions.any fun o =>
        o.fieldStr? "value" == some candId && (o.fieldStr? "provider_id").isNone
    resolveSuccessor? backend routedModel isOffered allAccounts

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

/-- Format `recommended` in the caller's shorthand style for `consult_model`, preserving short
    Claude family aliases (`opus-5` -> `opus-5.5`, `fable-5.1` -> `fable-5.2`, `sonnet-4.6` -> `sonnet-5.5`)
    and bare family IDs (`gpt-6.2-astra` -> `gpt-6.3-astra`) whenever `consultModel?` round-trips. -/
def formatRecommendedForCaller (isConsult : Bool) (backend selected succId : String) : String :=
  if isConsult && !(selected.contains '/') then
    match resolveModelProvider? backend succId with
    | some (_, _, bareSucc) =>
      let shortClaude? : Option String :=
        if (selected.startsWith "opus-" || selected.startsWith "fable-" ||
            selected.startsWith "sonnet-" || selected.startsWith "haiku-") &&
            bareSucc.startsWith "claude-" then
          match (bareSucc.drop 7).toString.splitOn "-" with
          | [fam, maj, minVer] => some s!"{fam}-{maj}.{minVer}"
          | [fam, maj] => some s!"{fam}-{maj}"
          | _ => some (bareSucc.drop 7).toString
        else none
      match shortClaude? with
      | some aliasCand =>
        if OrbCore.ProxyModelRouting.consultModel? aliasCand == some succId then aliasCand
        else if OrbCore.ProxyModelRouting.consultModel? bareSucc == some succId then bareSucc
        else succId
      | none =>
        if OrbCore.ProxyModelRouting.consultModel? bareSucc == some succId then bareSucc
        else succId
    | none => succId
  else succId

def mkSupersededWarningObj (selected recommendedOut : String) : JVal :=
  .obj #[
    ("warning", .str "SUPERSEDED_MODEL"),
    ("selected", .str selected),
    ("recommended", .str recommendedOut),
    ("reason", .str "Newer stable generation available")
  ]

/-- Authoritative warning evaluation over full pre-truncation `backendOptions` and `allAccounts`. -/
def supersededWarningForOptions?
    (isConsult : Bool)
    (backend rawSelected routedModel : String)
    (backendOptions : Array JVal)
    (allAccounts : Array JVal) : Option JVal := do
  let selected := rawSelected.trimAscii.toString
  if selected.isEmpty then none
  let succId ← resolveBackendModelSuccessor? backend routedModel backendOptions allAccounts
  let recommendedOut := formatRecommendedForCaller isConsult backend selected succId
  return mkSupersededWarningObj selected recommendedOut

/-- Capability-document fallback used by unit tests supplying a `capabilityModels?` stub.
    Uses `harness_options[backend]` when provided, otherwise `harnesses[backend]` (strictly scoped
    to `backend` — never inferring harness membership from another harness's `lifecycle` entry),
    and `all_accounts` when provided, otherwise `accounts`. -/
def supersededWarningJson?
    (isConsult : Bool)
    (backend rawSelected routedModel : String)
    (capModels : JVal) : Option JVal := do
  let selected := rawSelected.trimAscii.toString
  if selected.isEmpty then none
  let accounts :=
    ((capModels.fieldArr? "all_accounts").orElse (fun _ => capModels.fieldArr? "accounts")).getD #[]
  if let some fullOpts := (capModels.fieldOrNull "harness_options").fieldArr? backend then
    supersededWarningForOptions? isConsult backend selected routedModel fullOpts accounts
  else
    let some harnessArr := (capModels.fieldOrNull "harnesses").fieldArr? backend
      | none
    let synthOpts := (harnessArr.filterMap JVal.asStr?).map fun id => .obj #[("value", .str id)]
    supersededWarningForOptions? isConsult backend selected routedModel synthOpts accounts

end OrbCore.ModelLifecycle
