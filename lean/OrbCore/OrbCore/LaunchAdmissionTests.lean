import OrbCore.LaunchAdmission
import OrbCore.Cyber
import OrbBin.Json

/-! Launch admission matrix (`docs/spec-cards/launch-admission.md`): every cell of harness ×
    placement × router × VPN state × account marks × request in
    `shared/orb-spec/fixtures/launch-admission.json` is decided by the code the launch paths and
    the proxy run (`OrbCore.LaunchAdmission.admitLaunch`) and must equal the first rule of the
    fixture that matches it. Replays the refusal orders of #2355 and #2359. -/
namespace OrbCore.LaunchAdmissionTests

open OrbBin.Json
open OrbCore.Proxy
open Orb.LaunchAdmission
open OrbCore.LaunchAdmission

private def ready? {α : Type} : AccountChoice α → Option α
  | .ready a => some a
  | _ => none

private theorem scan_first {α : Type} (login usable blocked : α → Bool)
    (xs : List α) (fallback : AccountChoice α) (h : ready? fallback = none) :
    ready? (scanAccounts (m := Id) login usable blocked xs fallback) =
      xs.find? (fun a => login a && usable a && !blocked a) := by
  induction xs generalizing fallback with
  | nil => exact h
  | cons a rest ih =>
    cases hl : login a <;> cases hu : usable a <;> cases hb : blocked a <;>
      simp [scanAccounts, List.find?, hl, hu, hb, ready?, pure, bind] <;>
      apply ih <;> cases fallback <;> simp_all [ready?]

/-- With fixed observations the actual effectful selector, specialized to Id,
    admits exactly the first eligible candidate. The right side independently
    specifies priority, availability, login and routing over the full list. -/
theorem first_eligible {α : Type} (xs : Array α) (login usable blocked : α → Bool) :
    ready? (chooseAccountDetailed (m := Id) xs login usable blocked) =
      xs.toList.find? (fun a => login a && usable a && !blocked a) :=
  scan_first login usable blocked xs.toList .noAccount rfl

theorem grant_progress {α : Type} (xs : Array α) (login usable blocked : α → Bool) :
    (ready? (chooseAccountDetailed (m := Id) xs login usable blocked)).isSome = true ↔
      ∃ a ∈ xs.toList, login a = true ∧ usable a = true ∧ blocked a = false := by
  rw [first_eligible]
  simp [and_assoc]

structure Cell where
  harness : String
  placement : String
  router : Bool
  vpn : String
  mark : String
  request : String
  deriving Repr, Inhabited

def Cell.label (c : Cell) : String :=
  s!"{c.harness}/{c.placement}/router={c.router}/vpn={c.vpn}/mark={c.mark}/request={c.request}"

private def strings (v : JVal) : Array String :=
  match v with
  | .str s => #[s]
  | .arr xs => xs.filterMap JVal.asStr?
  | _ => #[]

/-- A rule field that is absent matches anything; a string or a list of strings matches its values. -/
private def ruleMatches (rule : JVal) (c : Cell) : Bool :=
  let strField (k v : String) := match rule.field? k with
    | none => true
    | some j => (strings j).contains v
  strField "harness" c.harness && strField "placement" c.placement && strField "vpn" c.vpn &&
    strField "mark" c.mark && strField "request" c.request &&
    (match rule.fieldBool? "router" with | none => true | some r => r == c.router)

/-- The chain that serves `family`'s models: one pooled subscription target over the family's
    accounts (each addressable through its own sidecar prefix), or API-key targets for xAI. -/
private def familyChain (family : String) (accounts : Array Account) (model : String) : RoutingChain :=
  let own := accounts.filter (·.provider == family)
  let targets : Array ProviderTarget :=
    if family == "xai" then
      own.map fun a => {
        accountId := a.id, provider := "xai", baseUrl := "https://api.x.ai/v1", apiKey := "fixture",
        modelId := model, sourceAccountIds := #[a.id] }
    else
      #[{ accountId := s!"cliproxyapi:{family}", provider := family, baseUrl := "http://127.0.0.1:8317/v1",
          apiKey := "cli-key", modelId := model, sourceAccountIds := own.map (·.id),
          sourceCredentials := own.map fun a => (a.id, ⟨family, s!"{a.id}.json", s!"orb-{a.id}"⟩) }]
  { id := s!"{family}-chain", name := family, targets }

private def parseAccounts (arr : Array JVal) : Array (Account × String × String × Bool) :=
  arr.map fun j =>
    ({ id := (j.fieldStr? "id").getD "", provider := (j.fieldStr? "provider").getD "",
       vpn := (j.fieldBool? "vpn").getD false },
     (j.fieldStr? "exit").getD "", (j.fieldStr? "access").getD "", (j.fieldBool? "reserved").getD false)

/-- The decision for one cell, by the code the launch paths run. -/
def decideCell (fx : JVal) (c : Cell) : Except String String := do
  let family ← ((fx.field? "harness_family").bind (·.fieldStr? c.harness)).elim (.error "no family") .ok
  let set ← ((fx.field? "account_sets").bind (·.fieldArr? s!"{family}/{c.vpn}/{c.mark}")).elim
    (.error s!"no account set {family}/{c.vpn}/{c.mark}") .ok
  let model ← (((fx.field? "family_requests").bind (·.field? family)).bind (·.fieldStr? c.request)).elim
    (.error s!"no {c.request} model for {family}") .ok
  let placement ← (Placement.ofString? c.placement).elim (.error s!"placement {c.placement}") .ok
  let rows := parseAccounts set
  let accounts := rows.map (·.1)
  let facts : Facts := {
    placement, harness := c.harness, router := c.router, accounts
    exitUnavailable := (rows.filter (!·.2.1.isEmpty)).map fun r => (r.1.id, r.2.1)
    chain := familyChain family accounts model
    caps := (rows.filter (!·.2.2.1.isEmpty)).map fun r => (r.1.id, r.2.2.1)
    reserved := (rows.filter (·.2.2.2)).map (·.1.id)
    need? := OrbCore.Cyber.requiredAccountAccess? model none }
  return match admitLaunch facts with
    | .ok route => route.label
    | .error code => code

def run : IO Unit := do
  let raw ← IO.FS.readFile "shared/orb-spec/fixtures/launch-admission.json"
  let .ok fx := parse raw | throw (IO.userError "launch admission: fixture does not parse")
  let axes := (fx.field? "axes").getD .null
  let harnesses := ((axes.field? "harness").map strings).getD #[]
  let placements := ((axes.field? "placement").bind JVal.asObj?).map (·.map Prod.fst) |>.getD #[]
  let vpns := ((axes.field? "vpn").bind JVal.asObj?).map (·.map Prod.fst) |>.getD #[]
  let rules := (fx.fieldArr? "rules").getD #[]
  if harnesses.size != 6 || placements.size != 3 || vpns.size != 4 || rules.isEmpty then
    throw (IO.userError "launch admission: fixture axes or rules missing")
  let mut ruleHits : Array Nat := rules.map (fun _ => 0)
  let mut failures : Array String := #[]
  let mut cells : Nat := 0
  for h in harnesses do
    let family := ((fx.field? "harness_family").bind (·.fieldStr? h)).getD ""
    let marks := ((fx.field? "family_marks").bind (·.fieldArr? family)).map (·.filterMap JVal.asStr?) |>.getD #[]
    let requests := ((fx.field? "family_requests").bind (·.field? family)).bind JVal.asObj?
      |>.map (·.map Prod.fst) |>.getD #[]
    if marks.isEmpty || requests.isEmpty then
      failures := failures.push s!"{h}: no marks or requests for family `{family}`"
    for p in placements do
      for router in [true, false] do
        for v in vpns do
          for m in marks do
            for q in requests do
              let c : Cell := { harness := h, placement := p, router, vpn := v, mark := m, request := q }
              cells := cells + 1
              match (List.range rules.size).find? (fun i => ruleMatches rules[i]! c) with
              | none => failures := failures.push s!"{c.label}: no rule decides this cell"
              | some i =>
                ruleHits := ruleHits.modify i (· + 1)
                let expect := (rules[i]!.fieldStr? "expect").getD ""
                match decideCell fx c with
                | .error e => failures := failures.push s!"{c.label}: {e}"
                | .ok got =>
                  if got != expect then
                    failures := failures.push s!"{c.label}: expected {expect} (rule {i + 1}), got {got}"
  for i in [0:rules.size] do
    if ruleHits[i]! == 0 then failures := failures.push s!"rule {i + 1} decides no cell"
  -- The named regressions, decided by the code and by the rules alike.
  for r in (fx.fieldArr? "regressions").getD #[] do
    let c : Cell := {
      harness := (r.fieldStr? "harness").getD "", placement := (r.fieldStr? "placement").getD ""
      router := (r.fieldBool? "router").getD false, vpn := (r.fieldStr? "vpn").getD ""
      mark := (r.fieldStr? "mark").getD "", request := (r.fieldStr? "request").getD "" }
    let expect := (r.fieldStr? "expect").getD ""
    let byRule := ((rules.find? (ruleMatches · c)).bind (·.fieldStr? "expect")).getD ""
    match decideCell fx c with
    | .ok got =>
      if got != expect || byRule != expect then
        failures := failures.push s!"regression #{(r.fieldNat? "pr").getD 0} {c.label}: expected {expect}, code {got}, rules {byRule}"
    | .error e => failures := failures.push s!"regression {c.label}: {e}"
  if cells < 600 then failures := failures.push s!"matrix too small: {cells} cells"
  -- Priority-order waterfilling + reserve-only exclusion tests.
  let wfAccounts : Array Account := #[
    { id := "a0", provider := "antigravity", vpn := true, enabled := true, hasLogin := true, reserveOnly := false, softCap := 2 },
    { id := "a1", provider := "antigravity", vpn := true, enabled := true, hasLogin := true, reserveOnly := false, softCap := 2 },
    { id := "res", provider := "antigravity", vpn := false, enabled := true, hasLogin := true, reserveOnly := true, softCap := 2 }
  ]
  let pickWf (loads : String → Nat) (pref? : Option String) (usable : String → Bool) (blocked : String → Bool) : Option String :=
    (ready? (chooseAccountWaterfill (m := Id) wfAccounts (·.hasLogin) (·.reserveOnly) (·.softCap)
      (fun a => loads a.id) (fun a => pref? == some a.id) (fun a => usable a.id) (fun a => blocked a.id))).map (·.id)
  -- 1. Priority order when under softCap: a0 gets turns 1 and 2 before touching a1.
  if pickWf (fun _ => 0) none (fun _ => true) (fun _ => false) != some "a0" then
    failures := failures.push "waterfill: empty loads must pick a0"
  if pickWf (fun id => if id == "a0" then 1 else 0) none (fun _ => true) (fun _ => false) != some "a0" then
    failures := failures.push "waterfill: a0 at load 1 (< cap 2) must still pick a0"
  -- 2. Spill to a1 once a0 reaches softCap = 2.
  if pickWf (fun id => if id == "a0" then 2 else 0) none (fun _ => true) (fun _ => false) != some "a1" then
    failures := failures.push "waterfill: a0 at cap 2 must spill to a1"
  -- 3. Overflow (>= softCap on all non-reserve): pick least-loaded non-reserve, NEVER reserve.
  if pickWf (fun id => if id == "a0" then 3 else if id == "a1" then 2 else 0) none (fun _ => true) (fun _ => false) != some "a1" then
    failures := failures.push "waterfill: overflow must pick least-loaded non-reserve (a1), not reserve"
  if pickWf (fun id => if id == "a0" then 4 else if id == "a1" then 4 else 0) none (fun _ => true) (fun _ => false) != some "a0" then
    failures := failures.push "waterfill: tied overflow must break ties by priority (a0), never reserve"
  -- 4. Sticky affinity: keep a1 when preferred and under softCap, even if a0 is also under softCap.
  if pickWf (fun _ => 0) (some "a1") (fun _ => true) (fun _ => false) != some "a1" then
    failures := failures.push "waterfill: sticky affinity must keep preferred a1 when under cap"
  -- 5. Reserve-only fallback: only used when every non-reserve account is unusable or VPN-blocked.
  if pickWf (fun _ => 0) none (fun id => id == "res") (fun _ => false) != some "res" then
    failures := failures.push "waterfill: must fall back to reserve when all non-reserve accounts are unusable"
  if pickWf (fun _ => 0) none (fun _ => true) (fun id => id != "res") != some "res" then
    failures := failures.push "waterfill: must fall back to reserve when all non-reserve accounts are VPN-blocked"
  unless failures.isEmpty do
    throw (IO.userError (s!"launch admission matrix: {failures.size} failure(s):\n" ++
      String.intercalate "\n" (failures.toList.take 40)))
  IO.println s!"launch admission matrix: {cells} cells, {rules.size} rules + waterfill OK"

end OrbCore.LaunchAdmissionTests
