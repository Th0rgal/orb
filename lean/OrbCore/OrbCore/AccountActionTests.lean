import OrbCore.RemoteDispatch
import OrbCore.ProviderUsageAndLogin
import OrbBin.Json

/-! "Verify with Google" on a failed turn (`docs/spec-cards/account-verification-action.md`).
    The `error` event of a turn Google refused pending verification names the account by Orb's
    provider id and nothing else (`shared/orb-spec/fixtures/account-verification-action.json`,
    `core_events`), and the provider list that clients resolve it against shows the account in
    full only to the member who added it and to admins. -/
namespace OrbCore.AccountActionTests

open OrbBin.Json
open OrbCore.ProviderUsageAndLogin

private def account (id email createdBy : String) : HydratedProvider :=
  { (default : HydratedProvider) with
    id, name := s!"Antigravity ({email})", providerType := "antigravity", accountEmail := email,
    hasOAuth := true, enabled := true, createdByUserId := createdBy }

def run : IO Unit := do
  let raw ← IO.FS.readFile "shared/orb-spec/fixtures/account-verification-action.json"
  let .ok fx := parse raw | throw (IO.userError "account action: fixture does not parse")
  let events := (fx.fieldArr? "core_events").getD #[]
  if events.size < 5 then throw (IO.userError "account action: core_events missing")
  let mut failures : Array String := #[]
  for ev in events do
    let name := (ev.fieldStr? "name").getD "?"
    let got := renderCompact (OrbCore.RemoteDispatch.turnErrorPayload ((ev.fieldStr? "backend").getD "")
      ((ev.fieldStr? "message").getD "") (ev.fieldStr? "account"))
    let want := renderCompact ((ev.field? "payload").getD .null)
    if got != want then failures := failures.push s!"{name}: expected {want}, got {got}"
    -- Whatever the payload, it never carries a Google URL or the account's email.
    if got.contains '@' || (got.toLower.splitOn "google.com").length > 1 then
      failures := failures.push s!"{name}: payload leaks an identifier: {got}"
  -- History reads keep the reference: the stored-event JSON carries it in `metadata`.
  if let some first := events[0]? then
    let payload := renderCompact ((first.field? "payload").getD .null)
    let stored := OrbCore.Store.renderStoredMissionEventJson 7 "m-agy" 7 "error" payload "2026-12-01T10:00:00Z"
    let md := ((parse stored).toOption.bind (·.field? "metadata")).getD .null
    unless md.field? "account_action" == (first.field? "payload").bind (·.field? "account_action") &&
        md.fieldStr? "code" == some "antigravity_verification_required" do
      failures := failures.push s!"stored error event drops the account action: {stored}"
  -- Owner-only resolution: the reference resolves to the account's email, usage and
  -- `added_by_me` only for the member who added it and for admins.
  let mine := account "ag-ben" "ben@example.test" "u-ben"
  let pool := account "ag-pool" "pool@example.test" ""
  let hps := #[mine, pool]
  let view (hp : HydratedProvider) (admin : Bool) (caller : String) :=
    renderHydratedProviderForCaller hps hp admin caller #[]
  let manages (jv : JVal) := jv.fieldBool? "added_by_me" == some true
  let email (jv : JVal) := jv.fieldStr? "account_email"
  let owner := view mine false "u-ben"
  unless manages owner && email owner == some "ben@example.test" do
    failures := failures.push s!"owner does not get the full view: {renderCompact owner}"
  let other := view mine false "u-eve"
  if manages other || (email other).isSome then
    failures := failures.push s!"another member resolves the owner's account: {renderCompact other}"
  let memberPool := view pool false "u-ben"
  if manages memberPool || (email memberPool).isSome then
    failures := failures.push s!"a member resolves the admin pool account: {renderCompact memberPool}"
  unless googlePlanManagerId "u-one, u-two " "u-two" &&
      !googlePlanManagerId "u-one, u-two" "u" && !googlePlanManagerId "," "" &&
      !googlePlanManagerId "" "u-two" do
    failures := failures.push "plan delegation requires an exact nonempty user ID"
  let delegated (hp : HydratedProvider) :=
    renderHydratedProviderForCaller hps hp false "u-two" #[] (planManager := true)
  let offline := { pool with hasOAuth := false }
  unless providerListedFor offline false "u-two" true && !providerListedFor offline false "u-other" &&
      !providerListedFor { offline with providerType := "codex" } false "u-two" true do
    failures := failures.push "delegated visibility of disconnected accounts is Google-only"
  let delegatedPool := delegated pool
  unless email delegatedPool == some "pool@example.test" && !manages delegatedPool &&
      (delegatedPool.field? "created_by_user_id").isNone &&
      (email (delegated { pool with providerType := "codex" })).isNone do
    failures := failures.push "plan managers see only the extra Google email, without ownership"
  let adminPool := view pool true "u-admin"
  unless email adminPool == some "pool@example.test" do
    failures := failures.push s!"admin does not get the pool account in full: {renderCompact adminPool}"
  let usage := JVal.obj #[("status", .str "needs_verification"), ("account_email", .str "pool@example.test"),
    ("verification_url", .str "https://accounts.google.com/signin/continue?x=1")]
  let scrubbed := projectMemberProviderUsageJv usage "Antigravity"
  if (scrubbed.fieldStr? "verification_url").isSome || (scrubbed.fieldStr? "account_email").isSome then
    failures := failures.push s!"member usage keeps the verification URL or email: {renderCompact scrubbed}"
  unless failures.isEmpty do
    throw (IO.userError (s!"account verification action: {failures.size} failure(s):\n" ++
      String.intercalate "\n" failures.toList))
  IO.println s!"account verification action: {events.size} events, owner-only resolution OK"

end OrbCore.AccountActionTests
