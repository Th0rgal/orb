/-
  Google AI Ultra plan sign-ins per Antigravity account (`GoogleAiPlanAccounts`): account choice,
  outcomes, lending and write-back, the Core-host and node turn setups, the sign-in driver against
  a fake harness behind a fake `script`, the relay's HTTP `CONNECT` credential, and that no answer,
  state file or log line holds a credential. Nothing here reaches Google.
-/
import OrbCore.GoogleAiPlanAccounts
import OrbCore.AccountVpnRelay
import OrbCore.RemoteDispatch

namespace OrbCore.GoogleAiPlanAccountsTests

open OrbBin.Json OrbCore.GoogleAiPlanAccounts

/-- Two local requests cannot reuse one grant for different missions,
    harnesses or models. Normalize only the spelling that Core normalizes. -/
theorem local_grant_identity (g : JVal) (m h model m' h' model' : String)
    (first : OrbBin.GoogleAiPlan.matchesLocalGrant m h model g = true)
    (second : OrbBin.GoogleAiPlan.matchesLocalGrant m' h' model' g = true) :
    m = m' ∧ h.trimAscii.toString.toLower = h'.trimAscii.toString.toLower ∧
      model.trimAscii.toString = model'.trimAscii.toString := by
  simp only [OrbBin.GoogleAiPlan.matchesLocalGrant, Bool.and_eq_true, beq_iff_eq] at first second
  exact ⟨Option.some.inj (first.1.1.1.symm.trans second.1.1.1),
         Option.some.inj (first.1.1.2.symm.trans second.1.1.2),
         Option.some.inj (first.1.2.symm.trans second.1.2)⟩

/-- With available monthly quota, a grant recovers even after a blocked or leased
    predecessor. Account order and other accounts' states are arbitrary. -/
theorem replacement_usable (st : State) (a h : String) (now : Nat)
    (live : now < OrbBin.GoogleAiPlan.pilotEndEpoch)
    (available : monthlyPark? st a now = none)
    (remaining : monthlyPark? (replacement st a h now) a now = none) :
    usable (replacement st a h now) a h now = true := by
  have free : leased (replacement st a h now) a h now = false := by
    simp [replacement, available, retireLogin, leased]
    intro i hi
    split
    · simp
    · rename_i different
      intro _ ha hh
      exact (different ⟨ha, hh⟩).elim
  simp only [usable, remaining, free]
  simp [replacement, available, findLogin?, blocking, live, Array.find?_append]

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"google ai plan accounts: {label}")

private def hasSub (s pat : String) : Bool := (s.splitOn pat).length > 1

private def writeExec (path content : String) : IO Unit := do
  IO.FS.writeFile path content
  discard <| IO.Process.output { cmd := "chmod", args := #["700", path] }

private def okIs (r : Except String String) (v : String) : Bool :=
  match r with
  | .ok x => x == v
  | .error _ => false

private def mode (path : String) : IO Nat := do
  return ((← OrbBin.PosixExt.statPath path).mode &&& 0o777).toNat

private def piLogin (refresh : String) : String :=
  "{\"google-ai-ultra\":{\"type\":\"oauth\",\"access\":\"acc-" ++ refresh ++ "\",\"refresh\":\"" ++ refresh ++
    "\",\"expires\":1,\"dpopKey\":{\"kty\":\"EC\",\"d\":\"secret-key-" ++ refresh ++ "\"}}}"

/-- The sign-in Core keeps for Pi (`connect`'s input): the `google-ai-ultra` entry, not the file. -/
private def piKept (refresh : String) : String :=
  (OrbBin.GoogleAiPlan.loginOf? "pi" (piLogin refresh)).getD ""

/-- Choice and outcomes on a state built in memory. -/
private def choiceTests : IO Unit := do
  let now := 1797000000
  let st : State := {
    logins := #[
      { account := "a", harness := "pi", status := "monthly_used", detail := "3 days", parkedUntil := now + 3 * 86400 },
      { account := "b", harness := "pi", status := "reconnect" },
      { account := "c", harness := "pi" },
      { account := "c", harness := "opencode", status := "not_eligible" },
      { account := "d", harness := "pi" }],
    leases := #[{ mission := "m0", account := "d", harness := "pi", tokenSha := "x", startedAt := now, expires := now + 60 }] }
  check (usable st "c" "pi" now && !usable st "a" "pi" now && !usable st "b" "pi" now && !usable st "d" "pi" now &&
    !usable st "c" "opencode" now && !usable st "e" "pi" now) "usable"
  check (usable st "a" "pi" (now + 3 * 86400) && usable st "d" "pi" (now + 61)) "a park and a lease run out"
  let never : String → IO Bool := fun _ => pure false
  check (okIs (← choose st #["a", "b", "c", "d"] "pi" now never) "c") "choose passes over parked, reconnect and leased"
  check (okIs (← choose st #["d", "c"] "pi" now never) "c") "priority order among usable"
  match ← choose st #["c"] "pi" now (fun a => pure (a == "c")) with
  | .error e => check (hasSub e "VPN route") "a waiting route is refused, not run"
  | .ok _ => check false "a waiting route is refused, not run"
  match ← choose st #["a"] "pi" now never with
  | .error e => check (hasSub e "monthly" && hasSub e "72 h") s!"monthly refusal says when: {e}"
  | .ok _ => check false "monthly refusal"
  match ← choose st #["d"] "pi" now never with
  | .error e => check (hasSub e "in use") s!"leased refusal: {e}"
  | .ok _ => check false "leased refusal"
  match ← choose st #["b"] "pi" now never with
  | .error e => check (hasSub e "sign in again") s!"reconnect refusal: {e}"
  | .ok _ => check false "reconnect refusal"
  match ← choose st #["x", "y"] "opencode" now never with
  | .error e => check (hasSub e "No account") "no sign-in"
  | .ok _ => check false "no sign-in"
  check (hasSub (unavailableReason st #["c"] "opencode" now) "eligible" &&
    !hasSub (unavailableReason st #["c"] "opencode" now) "monthly") "ineligible is distinct from quota"
  let probes ← IO.mkRef (#[] : Array String)
  let pick ← choose st #["e", "b", "c", "a", "d"] "pi" now fun a => do
    probes.modify (·.push a)
    return false
  check (okIs pick "c" && (← probes.get) == #["c"]) "no route effects for unavailable or later candidates"
  check (!(← choose st #["c"] "pi" OrbBin.GoogleAiPlan.pilotEndEpoch never).isOk) "pilot end refuses a valid login"
  -- Outcomes.
  let l : Login := { account := "c", harness := "pi" }
  let monthly := applyOutcome l now (.monthly, "12 days")
  check (monthly.status == "monthly_used" && monthly.parkedUntil == now + 12 * 86400) "monthly parks until the reset"
  check ((applyOutcome monthly now (.ok, "")).parkedUntil == 0 && (applyOutcome monthly now (.ok, "")).status == "ok") "success clears"
  check ((applyOutcome l now (.reconnect, "")).status == "reconnect" && (applyOutcome l now (.ineligible, "")).status == "not_eligible") "reconnect, not eligible"
  check (shownStatus monthly (now + 12 * 86400) == "ok" && shownStatus l OrbBin.GoogleAiPlan.pilotEndEpoch == "ended") "shown status"
  -- What the pickers and the Inference page get: models per harness, statuses, never a credential.
  check (offers st #["c"] "pi" now && !offers st #["c"] "opencode" now && !offers st #["x"] "pi" now &&
    offers st #["a"] "pi" now) "models for a harness with a sign-in Google has not refused"
  check (!offers st #["c"] "pi" OrbBin.GoogleAiPlan.pilotEndEpoch) "no models after the pilot"
  let ov := overview st #[("c", true), ("b", false)] now
  check (((ov.fieldArr? "accounts").getD #[]).size == 2 && ov.fieldBool? "ended" == some false) "overview"
  -- State round trip.
  let back := State.ofJson ((parse (renderCompact st.toJson)).toOption.getD .null)
  check (back.logins == st.logins && back.leases == st.leases) "state JSON round trip"

/-- Lending, write-back and outcomes on a real state file and the sealed store. -/
private def lendTests (root : String) : IO Unit := do
  let now := 1797000000
  let fake := renderCompact (.obj #[("type", .str "oauth"), ("access", .str "fixture"),
    ("expires", JVal.nat ((now + 3600) * 1000))])
  check (← connect root "meter" "pi" fake now).isOk "meter fixture"
  refreshMeter root "meter" now fun _ => pure (some (625, now + 3600))
  let view := renderCompact (overview (← load root) #[("meter", true)] now)
  check (hasSub view "62.5" && !hasSub view "fixture") "monthly meter without login material"
  refreshMeter root "meter" (now + 1) fun _ => pure (some (1000, now + 3600))
  let metered ← load root
  check (!usable metered "meter" "pi" now && usable metered "meter" "pi" (now + 3600)) "meter reset"
  disconnect root "meter" "pi"
  check (← connect root "acct-1" "pi" (piKept "r1") now).isOk "connect seals"
  check (← connect root "acct-1" "opencode" "[{\"id\":\"c1\"}]" now).isOk "connect opencode"
  let stateText ← IO.FS.readFile (statePath root)
  check (!hasSub stateText "r1" && !hasSub stateText "secret-key") "the state file holds no credential"
  let .ok (login, token) ← lend root "m1" "acct-1" "pi" (pure (now + 10)) | check false "lend"; return
  check (login == piKept "r1" && !login.isEmpty) "lend returns the kept sign-in"
  check ((← lend root "m2" "acct-1" "pi" (pure (now + 11))).isOk == false) "one turn per sign-in"
  check ((← lend root "m2" "acct-1" "opencode" (pure (now + 11))).isOk) "the other harness's sign-in is separate"
  let st ← load root
  check (!hasSub (renderCompact st.toJson) token) "the state file holds only the lease token's hash"
  -- Write-back by lease token.
  let (code401, _) ← handleTurnLogin root "orb-plan-v1_wrong" (.obj #[]) (now + 20)
  check (code401 == 401) "an unknown lease is refused"
  let refreshed := piLogin "r2"
  let body := JVal.obj #[("login_b64", .str (OrbBin.PosixExt.base64Encode refreshed.toUTF8))]
  let (code, out) ← handleTurnLogin root token body (now + 20)
  check (code == 200 && out.fieldBool? "stored" == some true) "write-back stored"
  check (!hasSub (renderCompact out) "r2" && !hasSub (renderCompact out) token) "the answer holds no secret"
  let .ok sealed ← OrbCore.Managed.openPlanLogin root (slotOf "acct-1" "pi") | check false "open sealed"
  check (hasSub sealed "\"r2\"" && !hasSub sealed "other") "the refreshed sign-in replaced the old one"
  -- A garbage write-back is ignored.
  let (_, out2) ← handleTurnLogin root token (.obj #[("login_b64", .str (OrbBin.PosixExt.base64Encode "{}".toUTF8))]) (now + 21)
  check (out2.fieldBool? "stored" == some false) "a write-back without a sign-in is not stored"
  -- The monthly refusal is shared, but sign-in health stays per harness.
  let monthlyErr := "Monthly Google AI Ultra allowance reached (resets in 3d 4h). Use a Gemini API key until then."
  let (_, _) ← handleTurnLogin root token (.obj #[("finished", .bool true), ("error", .str monthlyErr)]) (now + 30)
  let st ← load root
  check ((findLogin? st "acct-1" "pi").map (·.status) == some "monthly_used" &&
    (findLogin? st "acct-1" "pi").map (·.parkedUntil) == some (now + 30 + 3 * 86400 + 4 * 3600)) "monthly parks"
  check ((findLogin? st "acct-1" "opencode").map (·.status) == some "ok") "the other harness is untouched"
  check (!st.leases.any (·.mission == "m1")) "finishing ends the lease"
  check ((← handleTurnLogin root token body (now + 31)).1 == 401) "an ended lease cannot write back"
  check (!(← lend root "m2" "acct-1" "pi" (pure (now + 31))).isOk &&
    leased (← load root) "acct-1" "opencode" (now + 31))
    "final eligibility check refuses a parked grant without ending another turn"
  -- A reconnect during a turn wins over that turn's write-back.
  discard <| finish root "m2" none (now + 35)
  let shared ← load root
  check (!usable shared "acct-1" "opencode" (now + 36) &&
    !usable (replacement shared "acct-1" "pi" (now + 36)) "acct-1" "opencode" (now + 37))
    "Pi exhaustion also blocks OpenCode after reconnect and concurrent completion"
  let account := ((overview shared #[("acct-1", true)] (now + 36)).fieldArr? "accounts").getD #[]
  check (account[0]!.fieldBool? "monthly_exhausted" == some true &&
    account[0]!.fieldNat? "monthly_used_percent" == some 100 &&
    account[0]!.fieldBool? "monthly_reset_known" == some true) "shared quota projection"
  clearStatus root "acct-1" "pi" (now + 38)
  let .ok (_, ta) ← lend root "parallel-a" "acct-1" "opencode" (pure (now + 39)) (jobId := "a")
    | check false "first OpenCode mission"; return
  check (usable (← load root) "acct-1" "opencode" (now + 39)) "busy OpenCode login stays selectable"
  let .ok (_, tb) ← lend root "parallel-b" "acct-1" "opencode" (pure (now + 39)) (jobId := "b")
    | check false "second OpenCode mission"; return
  let some la := leaseFor? (← load root) ta (now + 39) | check false "first lease"; return
  let some lb := leaseFor? (← load root) tb (now + 39) | check false "second lease"; return
  check (← storeBack root la "[{\"id\":\"c1\"}]").isOk "unchanged export"
  check (← storeBack root lb "[{\"id\":\"fresh\"}]").isOk "sibling refresh"
  check (!(← storeBack root la "[{\"id\":\"c1\"}]").isOk) "older export cannot undo refresh"
  discard <| finish root "parallel-a" (some monthlyErr) (now + 39) (jobId := "a")
  discard <| finish root "parallel-b" none (now + 39) (jobId := "b")
  check (!usable (← load root) "acct-1" "opencode" (now + 39)) "sibling success preserves monthly refusal"
  clearStatus root "acct-1" "opencode" (now + 39)
  let .ok (_, t3) ← lend root "m3" "acct-1" "opencode" (pure (now + 40)) | check false "lend m3"; return
  check ((← lend root "m3" "acct-1" "opencode" (pure (now + 40))).isOk) "a newer turn of the same mission replaces its lease"
  let st ← load root
  let some lease := st.leases.find? (·.mission == "m3") | check false "lease m3"; return
  discard <| connect root "acct-1" "opencode" "[{\"id\":\"c9\"}]" (now + 41)
  check (match ← storeBack root lease "[{\"id\":\"old\"}]" with | .error e => e == "google_ai_plan_login_replaced" | .ok _ => false) "reconnect wins"
  check ((← handleTurnLogin root t3 body (now + 42)).1 == 401) "the replaced lease token is dead"
  let never : String → IO Bool := fun _ => pure false
  check (okIs (← choose (← load root) #["acct-1"] "opencode" (now + 42) never) "acct-1")
    "reconnection restores eligibility before the old turn finishes"
  discard <| finish root "m3" (some "Provider not connected") (now + 43)
  check (usable (← load root) "acct-1" "opencode" (now + 43))
    "a late failure from a retired turn cannot poison a new grant"
  let .ok (_, old) ← lend root "m6" "acct-1" "opencode" (pure (now + 44)) | check false "lend m6"; return
  let some prior := leaseFor? (← load root) old (now + 44) | check false "lease m6"; return
  discard <| connect root "acct-1" "opencode" "[{\"id\":\"new\"}]" (now + 44)
  check ((leaseFor? (← load root) old (now + 44)).isNone) "same-second reconnect retires the prior lease"
  let .ok (_, fresh) ← lend root "m6" "acct-1" "opencode" (pure (now + 44)) | check false "fresh m6"; return
  release root "m6" old
  check ((← finish root "m6" (some monthlyErr) (now + 45) (some prior)).isNone &&
    (leaseFor? (← load root) fresh (now + 45)).isSome) "late completion cannot consume the replacement lease"
  discard <| finish root "m6" (some "socket not connected") (now + 46)
  check (usable (← load root) "acct-1" "opencode" (now + 46)) "transient failures preserve availability"
  -- A delayed poller must not take the replacement job's lease by mission.
  let lendJob := fun (job : String) =>
    lend root "remote" "acct-1" "opencode" (pure (now + 47)) (jobId := job)
  let .ok (_, originalToken) ← lendJob "job-old" | check false "first job"; return
  discard <| connect root "acct-other" "opencode" "[{\"id\":\"second\"}]" (now + 47)
  check (!(← lend root "remote" "acct-other" "opencode" (pure (now + 47)) (jobId := "busy")).isOk &&
    (leaseFor? (← load root) originalToken (now + 47)).isSome &&
    usable (← load root) "acct-other" "opencode" (now + 47)) "busy admission preserves original job and alternate slot"
  discard <| connect root "acct-1" "opencode" "[{\"id\":\"new\"}]" (now + 47)
  let .ok (_, replacementToken) ← lendJob "job-new" | check false "replacement job"; return
  check ((← finish root "remote" (some monthlyErr) (now + 48) (jobId := "job-old")).isNone &&
    (← finish root "remote" (some monthlyErr) (now + 48)).isNone &&
    (leaseFor? (← load root) replacementToken (now + 48)).isSome) "job identity survives a reload"
  check (← finish root "remote" none (now + 49) (jobId := "job-new")).isSome "current job can finish"
  let .ok (_, pending) ← lendJob "job-pending" | check false "pending grant"; return
  abandonRemoteTurn root "remote" "job-old"
  check (leaseFor? (← load root) pending (now + 49)).isSome "stale refusal preserves pending grant"
  abandonRemoteTurn root "remote" "job-pending"
  check ((leaseFor? (← load root) pending (now + 49)).isNone &&
    usable (← load root) "acct-1" "opencode" (now + 49)) "rejected admission releases only its own slot"
  -- Keep the exact grant present until finish so neither check can pass
  -- solely through a failed lookup after an intervening replacement.
  let .ok _ ← lendJob "job-retired" | check false "retired job"; return
  discard <| connect root "acct-1" "opencode" "[{\"id\":\"new\"}]" (now + 47)
  check ((← finish root "remote" (some monthlyErr) (now + 48) (jobId := "job-retired")).isNone &&
    usable (← load root) "acct-1" "opencode" (now + 48)) "retired job cannot settle"
  let .ok _ ← lend root "remote" "acct-1" "opencode" (pure (now + 47)) (ttl := 1) (jobId := "job-expired")
    | check false "expiring job"; return
  check ((← finish root "remote" (some monthlyErr) (now + 48) (jobId := "job-expired")).isNone &&
    usable (← load root) "acct-1" "opencode" (now + 48)) "expired job cannot settle"
  -- Selection before a slow VPN probe cannot authorize a grant after cutoff.
  let cutoff := OrbBin.GoogleAiPlan.pilotEndEpoch
  let clock ← IO.mkRef (cutoff - 1)
  check (usable (← load root) "acct-1" "opencode" (← clock.get)) "eligible before route setup"
  let late := lend root "late" "acct-1" "opencode" clock.get
  clock.set cutoff
  check (!(← late).isOk && !(← load root).leases.any (·.mission == "late"))
    "sample time at lending after the route probe"
  -- Success clears, reconnect marks, and a remote poller's finish without a lease is a no-op.
  discard <| lend root "m4" "acct-1" "pi" (pure (now + 50 + 4 * 86400))
  discard <| finish root "m4" none (now + 51 + 4 * 86400)
  check ((findLogin? (← load root) "acct-1" "pi").map (·.status) == some "ok") "success clears"
  discard <| lend root "m5" "acct-1" "pi" (pure (now + 60 + 4 * 86400))
  discard <| finish root "m5" (some "Your Google AI Ultra plan sign-in is no longer valid. Run /login to sign in again.") (now + 61 + 4 * 86400)
  check ((findLogin? (← load root) "acct-1" "pi").map (·.status) == some "reconnect") "reconnect"
  check ((← finish root "no-lease" none now).isNone) "finish without a lease"
  check (!(← lend root "m7" "acct-1" "pi" (pure (now + 62 + 4 * 86400))).isOk)
    "a sign-in requiring reconnection cannot be lent"
  clearStatus root "acct-1" "pi" now
  check ((findLogin? (← load root) "acct-1" "pi").map (·.status) == some "ok") "clear"
  disconnect root "acct-1" "pi"
  check (!(hasLogin (← load root) "acct-1" "pi") && (← OrbCore.Managed.openPlanLogin root (slotOf "acct-1" "pi")).isOk == false) "disconnect forgets and deletes"

/-- Switching accounts mid-turn (`RemoteDispatch.settlePlanFailover`, orb-locald's rerun): account A
    runs out of its monthly allowance before any output, the turn runs again on B and succeeds; once
    B runs out too, the next choice is refused with when the allowance resets. -/
private def failoverTests (root : String) : IO Unit := do
  let now := 1797000000
  let never : String → IO Bool := fun _ => pure false
  discard <| connect root "acct-a" "pi" (piKept "a1") now
  discard <| connect root "acct-b" "pi" (piKept "b1") now
  let candidates := #["acct-a", "acct-b"]
  check (okIs (← choose (← load root) candidates "pi" now never) "acct-a") "the turn starts on A"
  discard <| lend root "m-fo" "acct-a" "pi" (pure now)
  let monthly := "Monthly Google AI Ultra allowance reached (resets in 2d). Use a Gemini API key until then."
  check (OrbBin.GoogleAiPlan.switchesAccount (some monthly)) "a monthly refusal switches accounts"
  discard <| finish root "m-fo" (some monthly) (now + 1)
  check (okIs (← choose (← load root) candidates "pi" (now + 2) never) "acct-b") "the rerun runs on B"
  discard <| lend root "m-fo" "acct-b" "pi" (pure (now + 2))
  discard <| finish root "m-fo" none (now + 3)
  let st ← load root
  check ((findLogin? st "acct-b" "pi").map (·.status) == some "ok" &&
    (findLogin? st "acct-a" "pi").map (·.status) == some "monthly_used") "B succeeded, A stays parked"
  discard <| lend root "m-fo" "acct-b" "pi" (pure (now + 4))
  discard <| finish root "m-fo" (some monthly) (now + 5)
  let st ← load root
  check (!candidates.any (usable st · "pi" (now + 6))) "no account left"
  match ← choose st candidates "pi" (now + 6) never with
  | .error e => check (hasSub e "monthly" && hasSub e "resets in about") s!"all exhausted: {e}"
  | .ok _ => check false "all exhausted is refused"

/-- The client turn on 18 December exhausted OpenCode without affecting Pi.
    The overview and next grant must agree after each refusal and reconnect. -/
private def expiredOpenCodeTests (root : String) : IO Unit := do
  let now := 1797604204
  let never : String → IO Bool := fun _ => pure false
  let accounts := #["first", "second", "third", "fourth", "fifth", "sixth", "reserve"]
  let expired := some "Your Google AI Ultra plan sign-in expired. Run /connect to sign in with Google again."
  let login := "[{\"id\":\"fixture\"}]"
  for id in #["first", "second", "fifth", "reserve"] do
    check (← connect root id "opencode" login now).isOk "OpenCode fixture"
    check (← connect root id "pi" (piKept id) now).isOk "Pi fixture"
  for id in #["first", "fifth", "second", "reserve"] do
    let opts := if id == "fifth" then #[id] else accounts
    check (okIs (← choose (← load root) opts "opencode" now never) id) "skip expired accounts"
    check (← lend root "client-expiry" id "opencode" (pure now)).isOk "lend selected login"
    discard <| finish root "client-expiry" expired now
    let st ← load root
    check ((rows st id now).any (fun row => row.fieldStr? "harness" == some "opencode" &&
      row.fieldBool? "available" == some false && row.fieldStr? "status" == some "reconnect"))
      "the refusal updates the OpenCode row"
    check (usable st id "pi" now) "Pi remains usable"
  match ← choose (← load root) accounts "opencode" now never with
  | .error e => check (hasSub e "All 4 configured accounts" && hasSub e "OpenCode") "count only configured logins"
  | .ok _ => check false "no available OpenCode login"
  discard <| connect root "second" "opencode" login (now + 1)
  check (okIs (← choose (← load root) accounts "opencode" (now + 1) never) "second")
    "the reconnected account becomes eligible"

/-- Turns on Core's host: Pi's `auth.json` and OpenCode's import/export with a fake OpenCode. -/
private def hostTurnTests (root tmp : String) : IO Unit := do
  let now := 1797000000
  discard <| connect root "acct-2" "pi" (piKept "h1") now
  let .ok env ← prepareHostTurn root "mission-pi" "acct-2" "pi" "pi" (pure now) 2 | check false "prepare pi"; return
  let some dir := (env.find? (·.1 == "PI_CODING_AGENT_DIR")).map (·.2) | check false "pi env"; return
  let auth := s!"{dir}/auth.json"
  check ((← mode auth) == 0o600 && (← mode dir) == 0o700) "Pi's lent auth.json is 0600 in a 0700 directory"
  check ((OrbBin.GoogleAiPlan.piLogin? (← IO.FS.readFile auth)).bind (·.fieldStr? "refresh") == some "h1") "Pi reads the lent sign-in"
  check (!(← finishHostTurn root "mission-pi" (some "Provider not connected") (now + 2) 1) &&
    (← System.FilePath.pathExists auth)) "earlier generation cannot clean up the current Pi grant"
  IO.FS.writeFile auth (piLogin "h2")
  check (← finishHostTurn root "mission-pi" none (now + 5) 2) "finishHostTurn reports Pi lease ended"
  check (!(← System.FilePath.pathExists auth)) "the lent sign-in leaves the host"
  let .ok sealed ← OrbCore.Managed.openPlanLogin root (slotOf "acct-2" "pi") | check false "sealed pi"
  check (hasSub sealed "\"h2\"") "Pi's refreshed sign-in is kept"
  check (← prepareHostTurn root "mission-pi" "acct-2" "pi" "pi" (pure now) 3).isOk "prepare rejected host launch"
  abandonHostTurn root "mission-pi" 2
  check (← System.FilePath.pathExists auth) "older pre-start refusal cannot abandon current grant"
  abandonHostTurn root "mission-pi" 3
  check (!(← System.FilePath.pathExists auth) && usable (← load root) "acct-2" "pi" now)
    "matching pre-start refusal cleans files and releases grant"
  -- Stop removes the group from the reader before it can call onTurnFinished.
  -- Exercise real one-shot children and the host directory, not only the lease API.
  let mgr ← OrbBin.ClaudeControl.newWarmHarnessManager
  let mid := "mission-pi"
  let sleeper := s!"{tmp}/sleeping-pi"
  writeExec sleeper "#!/bin/sh\nexec sleep 30\n"
  let run := fun (gen : UInt64) (bin : String) (fenceOnExit : Bool) => do
    let .ok env ← prepareHostTurn root mid "acct-2" "pi" bin (pure now) gen
      | check false "prepare cancellable Pi"; return
    let spawned ← IO.mkRef false
    let result ← OrbBin.ClaudeControl.startHarnessTurn mgr mid "pi" bin tmp "fixture"
      (generation := gen) (callbacks := { oneShotSpawned? := some spawned }) (extraEnv := env)
      (launchAllowed := do return !fenceOnExit || !(← spawned.get))
      (afterOneShotReap := do
        abandonHostTurn root mid gen
        if gen == 4 then throw (IO.userError "injected cleanup failure"))
    check (result.isOk && (← spawned.get)) "registered Pi child"
  run 4 sleeper false
  OrbBin.ClaudeControl.stopHarnessBefore mgr mid 5
  check (← mgr.stoppingGroupsRef.get).isEmpty "throwing finalizer left a pending group"
  check (!(← System.FilePath.pathExists auth) && usable (← load root) "acct-2" "pi" now)
    "Stop returns the Pi grant before its six-hour expiry"
  run 5 sleeper false
  OrbBin.ClaudeControl.stopHarnessBefore mgr mid 0
  OrbBin.ClaudeControl.stopHarnessBefore mgr mid 5
  abandonHostTurn root mid 4
  let alive := (← OrbBin.ClaudeControl.getRunState? mgr mid).any (fun r => r.generation == 5 && !r.done) &&
    (← System.FilePath.pathExists auth) && !usable (← load root) "acct-2" "pi" now
  OrbBin.ClaudeControl.stopHarnessRunThrough mgr mid (some 5)
  check alive "a delayed Stop cannot kill the immediate replacement"
  -- With a stale epoch after spawn the callback is skipped without an explicit Stop.
  let fast := s!"{tmp}/fast-pi"
  writeExec fast "#!/bin/sh\nexit 0\n"
  run 6 fast true
  for _ in [:200] do
    if usable (← load root) "acct-2" "pi" now then break
    IO.sleep 25
  check (!(← System.FilePath.pathExists auth) && usable (← load root) "acct-2" "pi" now)
    "reader fenced after spawn releases its grant"
  check (← prepareHostTurn root "mission-pi" "acct-2" "pi" "pi" (pure now) 7).isOk "prepare expiring grant"
  IO.FS.writeFile s!"{dir}/session" "keep"
  let later := now + 6 * 3600
  let .ok (_, t) ← lend root "other" "acct-2" "pi" (pure later) | check false "expired slot"; return
  check (!(← System.FilePath.pathExists auth) && (← System.FilePath.pathExists s!"{dir}/session"))
    "expiry sweep removes only Pi sign-in, preserving sessions"
  release root "other" t
  -- A directory at the auth file path forces unlink to fail, even as root.
  check (← prepareHostTurn root "mission-pi" "acct-2" "pi" "pi" (pure later) 8).isOk "prepare failed cleanup"
  IO.FS.removeFile auth
  IO.FS.createDir auth
  let failure := some "Provider not connected"
  check (← finishHostTurn root "mission-pi" failure later 8) "failed cleanup must still settle"
  let ended ← load root
  check ((findLogin? ended "acct-2" "pi").any (·.status == "reconnect") &&
    ended.leases.any (fun l => l.dir == dir && l.retired && l.expires ≤ later)) "failed cleanup retains only cleanup"
  clearStatus root "acct-2" "pi" later
  check (!(← finishHostTurn root "mission-pi" failure later 8) && usable (← load root) "acct-2" "pi" later)
    "cleanup retry cannot replay the outcome"
  let .ok (_, remote) ← lend root "mission-pi" "acct-2" "pi" (pure later) (jobId := "remote-job")
    | check false "failed host cleanup cannot block a remote grant"; return
  check ((← load root).leases.any (·.dir == dir)) "failed expiry sweep must retain cleanup"
  release root "mission-pi" remote
  check (!(← prepareHostTurn root "m/ission-pi" "acct-2" "pi" "pi" (pure later) 9).isOk &&
    !(← load root).leases.any (·.mission == "m/ission-pi"))
    "same sanitized directory remains blocked"
  IO.FS.removeDir auth
  let .ok (_, swept) ← lend root "other" "acct-2" "pi" (pure later) | check false "retry cleanup"; return
  check (!(← load root).leases.any (·.dir == dir)) "successful sweep releases blocked directory"
  release root "other" swept
  check (← prepareHostTurn root "mission-pi" "acct-2" "pi" "pi" (pure later) 10).isOk "prepare cancelled grant"
  IO.FS.removeFile auth
  IO.FS.createDir auth
  abandonHostTurn root "mission-pi" 10
  let cancelled ← load root
  check (usable cancelled "acct-2" "pi" later &&
    cancelled.leases.any (fun l => l.dir == dir && l.retired && l.expires ≤ later))
    "failed cancellation cleanup releases the slot without dropping cleanup"
  IO.FS.removeDir auth
  let .ok (_, retryToken) ← lend root "mission-pi" "acct-2" "pi" (pure later) (jobId := "after-stop")
    | check false "post-cancellation grant"; return
  check (!(← load root).leases.any (·.dir == dir)) "next grant retries cancellation cleanup"
  release root "mission-pi" retryToken
  -- OpenCode, with a fake OpenCode 2.5.1 that stores the import in its data directory.
  let fake := s!"{tmp}/opencode-v2"
  writeExec fake ("#!/bin/sh\ncase \"$1 $2\" in\n" ++
    "  \"auth import\") mkdir -p \"$XDG_DATA_HOME/opencode\" && cp \"$3\" \"$XDG_DATA_HOME/opencode/cred.json\";;\n" ++
    "  \"auth export\") cat \"$XDG_DATA_HOME/opencode/cred.json\";;\n" ++
    "  \"run --standalone\") [ -z \"$ORB_PLAN_LOGIN_B64$ORB_PLAN_LEASE\" ] || { echo leaked >&2; exit 9; }; " ++
    "printf '[{\"id\":\"c1\",\"refresh\":\"o3\"}]' > \"$XDG_DATA_HOME/opencode/cred.json\"; echo '{\"type\":\"text\"}';;\n" ++
    "  *) echo 'opencode v2.5.1';;\nesac\n")
  discard <| connect root "acct-2" "opencode" "[{\"id\":\"c1\",\"refresh\":\"o1\"}]" now
  let broken := s!"{tmp}/broken-import"
  writeExec broken "#!/bin/sh\nmkdir -p \"$XDG_DATA_HOME/opencode\"; touch \"$XDG_DATA_HOME/opencode/cred.json\"; exit 1\n"
  check (!(← prepareHostTurn root "mission-oc" "acct-2" "opencode" broken (pure now) 2).isOk &&
    !(← System.FilePath.pathExists s!"{root}/core-turns/google-ai-plan/opencode/mission-oc") &&
    usable (← load root) "acct-2" "opencode" now) "failed import removes private files and releases grant"
  -- Pause a real import after it has started writing, then advance only
  -- the test clock. Neither expiry nor abandonment may race those writes.
  let checkImport := fun (generation : UInt64) (cancel : Bool) => do
    let delayed := s!"{tmp}/delayed-import-{generation}"
    writeExec delayed ("#!/bin/sh\nset -e\ntouch \"$0.entered\"\ni=0\n" ++
      "while ! test -f \"$0.resume\"; do i=$((i+1)); test \"$i\" -lt 250; sleep 0.02; done\n" ++
      "mkdir -p \"$XDG_DATA_HOME/opencode\"; touch \"$XDG_DATA_HOME/opencode/cred.json\"\n")
    let clock ← IO.mkRef now
    let preparing ← IO.asTask (prio := .dedicated)
      (prepareHostTurn root "slow" "acct-2" "opencode" delayed clock.get generation)
    for _ in [:200] do
      if ← System.FilePath.pathExists s!"{delayed}.entered" then break
      IO.sleep 20
    check (← System.FilePath.pathExists s!"{delayed}.entered") "slow import entered"
    let refused ← if cancel then do
        abandonHostTurn root "slow" generation
        pure true
      else do
        clock.set later
        let takeover ← lend root "new" "acct-2" "opencode" clock.get (jobId := "new")
        pure (!takeover.isOk)
    let occupied ← System.FilePath.pathExists s!"{root}/core-turns/google-ai-plan/opencode/slow/login.json"
    IO.FS.writeFile s!"{delayed}.resume" ""
    let .ok result := preparing.get | check false "slow import threw"; return
    check (refused && occupied) "in-flight import keeps its files and grant"
    check (!result.isOk && !(← System.FilePath.pathExists s!"{root}/core-turns/google-ai-plan/opencode/slow") &&
      usable (← load root) "acct-2" "opencode" (← clock.get)) "stale import cannot publish or leave unleased files"
  checkImport 11 false
  checkImport 12 true
  let .ok ocEnv ← prepareHostTurn root "mission-oc" "acct-2" "opencode" fake (pure now) 3 | check false "prepare opencode"; return
  let some data := (ocEnv.find? (·.1 == "XDG_DATA_HOME")).map (·.2) | check false "opencode env"; return
  check (hasSub (← IO.FS.readFile s!"{data}/opencode/cred.json") "o1") "OpenCode imported the lent sign-in"
  check (!(← prepareHostTurn root "mission-oc" "acct-2" "opencode" fake (pure (now + 1)) 4).isOk &&
    (← System.FilePath.pathExists s!"{data}/opencode/cred.json")) "refused setup leaves the active directory intact"
  check (ocEnv.any (· == ("OPENCODE_CONFIG_CONTENT", "{}"))) "no router configuration"
  IO.FS.writeFile s!"{data}/opencode/cred.json" "[{\"id\":\"c1\",\"refresh\":\"o2\"}]"
  check (← finishHostTurn root "mission-oc" (some "You've reached your monthly Google AI Ultra allowance in third-party apps. It resets in 12 days.") (now + 5) 3) "finishHostTurn reports OpenCode lease ended"
  check (!(← System.FilePath.pathExists data)) "OpenCode's turn directory is removed"
  let .ok ocSealed ← OrbCore.Managed.openPlanLogin root (slotOf "acct-2" "opencode") | check false "sealed opencode"
  check (hasSub ocSealed "o2") "OpenCode's refreshed sign-in is kept"
  check ((findLogin? (← load root) "acct-2" "opencode").map (·.status) == some "monthly_used") "outcome recorded"

/-- A node's OpenCode plan command, run with fakes: imports, runs without the lent secrets in its
    environment, and writes the refreshed sign-in back under the lease. -/
private def nodeCommandTests (tmp : String) : IO Unit := do
  let bin := s!"{tmp}/node-bin"
  IO.FS.createDirAll bin
  writeExec s!"{bin}/opencode-v2" ("#!/bin/sh\ncase \"$1 $2\" in\n" ++
    "  \"auth import\") mkdir -p \"$XDG_DATA_HOME/opencode\" && cp \"$3\" \"$XDG_DATA_HOME/opencode/cred.json\";;\n" ++
    "  \"auth export\") cat \"$XDG_DATA_HOME/opencode/cred.json\";;\n" ++
    "  \"run --standalone\") [ -z \"$ORB_PLAN_LOGIN_B64$ORB_PLAN_LEASE\" ] || { echo leaked >&2; exit 9; }; " ++
    "printf '[{\"id\":\"c1\",\"refresh\":\"n2\"}]' > \"$XDG_DATA_HOME/opencode/cred.json\"; echo '{\"type\":\"text\"}';;\n" ++
    "  *) echo 'opencode v2.5.1';;\nesac\n")
  -- Real nodes have `sandboxed-node opencode-acp --probe` succeed; plan turns must STILL use
  -- `opencode run --standalone` because `opencode acp` does not support `--standalone`.
  writeExec s!"{bin}/sandboxed-node" "#!/bin/sh\nif [ \"$2\" = \"--probe\" ]; then exit 0; fi\necho 'acp_should_not_run' >&2; exit 9\n"
  writeExec s!"{bin}/curl" "#!/bin/sh\ncat > \"$CURL_OUT\"\n"
  let curlOut := s!"{tmp}/curl.out"
  let cmd := "exec 3</dev/null; " ++ OrbCore.RemoteDispatch.openCodePlanCommand "google-ai-plan/gemini-4-neon" false "test-node"
  let path := ((← IO.getEnv "PATH").getD "/usr/bin:/bin")
  let out ← IO.Process.output { cmd := "sh", args := #["-c", cmd], env := #[
    ("PATH", some s!"{bin}:{path}"), ("HOME", some tmp), ("TMPDIR", some tmp), ("CURL_OUT", some curlOut),
    ("ORB_PLAN_LOGIN_B64", some (OrbBin.PosixExt.base64Encode "[{\"id\":\"c1\",\"refresh\":\"n1\"}]".toUTF8)),
    ("ORB_PLAN_LEASE", some "orb-plan-v1_lease"), ("ORB_PLAN_WRITEBACK_URL", some "https://core.example/api/google-ai-plan/turn-login")] }
  check (out.exitCode == 0) s!"node command ran: {out.stderr}"
  let some sent := (parse (← IO.FS.readFile curlOut)).toOption | check false "write-back body"; return
  check (sent.fieldStr? "lease" == some "orb-plan-v1_lease") "write-back carries the lease"
  check (((sent.fieldStr? "login_b64").bind OrbBin.PosixExt.base64Decode?).bind String.fromUTF8? == some "[{\"id\":\"c1\",\"refresh\":\"n2\"}]")
    "write-back carries the refreshed sign-in"
  check (!hasSub cmd "orb-plan-v1_lease" && !hasSub (out.stdout ++ out.stderr) "n1") "no secret in argv or output"
  let left ← (System.FilePath.mk tmp).readDir
  check (!left.any (·.fileName.startsWith "orb-plan-oc.")) "the turn directory is removed"

/-- A plan turn stops before staging the sign-in on a machine whose harness is older than the plan
    needs, naming the machine and the version it found (Pi 0.73.1 on ashur, 2026-12-10). -/
private def versionGuardTests (tmp : String) : IO Unit := do
  let bin := s!"{tmp}/guard-bin"
  IO.FS.createDirAll bin
  let path := ((← IO.getEnv "PATH").getD "/usr/bin:/bin")
  let runGuard (out : String) : IO IO.Process.Output := do
    writeExec s!"{bin}/pi" s!"#!/bin/sh\necho '{out}'\n"
    IO.Process.output {
      cmd := "sh",
      args := #["-c", OrbCore.RemoteDispatch.planVersionGuardShell "pi" "pi" "ashur" "echo cleaned >&2; " ++ "echo ran"],
      env := #[("PATH", some s!"{bin}:{path}")] }
  let old ← runGuard "0.73.1"
  check (old.exitCode == 1 && !hasSub old.stdout "ran" && hasSub old.stderr "cleaned" &&
      hasSub old.stderr "ashur has Pi 0.73.1; the Google AI Ultra plan needs Pi 1.9.0 or newer.")
    s!"an old Pi stops the turn with why: {old.stderr}"
  for ver in ["1.9.0", "pi 1.10.2", "2.0"] do
    let r ← runGuard ver
    check (r.exitCode == 0 && hasSub r.stdout "ran") s!"Pi {ver} runs the turn: {r.stderr}"
  let unread ← runGuard "unknown"
  check (unread.exitCode == 1 && hasSub unread.stderr "ashur has Pi of unknown version") "an unreadable version stops the turn"

/-- Poll a sign-in until it has finished (`completed` / `failed`), as the clients do. -/
private def awaitSignIn (id userId : String) : IO (Option (String × String)) :=
  waitFor 15 do
    match ← signInStatus id userId false with
    | some (phase, msg) => return if phase == "completed" || phase == "failed" then some (phase, msg) else none
    | none => return some ("gone", "")

/-- The harness's sign-in, driven through a fake `script` and a fake Pi. -/
private def signInTests (root tmp : String) : IO Unit := do
  let now := 1797000000
  let launcher := s!"{tmp}/fake-script"
  -- A terminal turns the Enter (`\r`) Orb types into `\n` for line-reading programs (ICRNL).
  writeExec launcher ("#!/bin/sh\n# script -q -e -f -c CMD /dev/null\nd=$(mktemp -d); mkfifo \"$d/in\"; exec 3<&0\n" ++
    -- dash gives a background job /dev/null as stdin even with `<&0`; fd 3 keeps the real one.
    "stdbuf -o0 tr '\\r' '\\n' <&3 > \"$d/in\" & t=$!\nsh -c \"$5\" < \"$d/in\"; rc=$?\n" ++
    "kill $t 2>/dev/null; rm -rf \"$d\"; exit $rc\n")
  let pi := s!"{tmp}/fake-pi"
  writeExec pi ("#!/bin/sh\n[ \"$1 $2 $3 $4\" = 'auth login google-ai-ultra --no-browser' ] || exit 3\n" ++
    "echo 'Open this URL to sign in:'\n" ++
    "echo '  https://accounts.google.com/o/oauth2/v2/auth?client_id=x&state=S1&nonce=n'\n" ++
    "printf 'paste the final URL from its address bar here: '\nread url\necho\n" ++
    "case \"$url\" in *state=S1*) ;; *) echo 'Failed to log in to Google AI Ultra plan: Sign-in state mismatch'; exit 1;; esac\n" ++
    "[ \"$HTTPS_PROXY\" = 'http://relay.example:1' ] || { echo 'Failed: no VPN proxy'; exit 1; }\n" ++
    "mkdir -p \"$PI_CODING_AGENT_DIR\"\n" ++
    "printf '%s' '" ++ piLogin "s1" ++ "' > \"$PI_CODING_AGENT_DIR/auth.json\"\necho 'Logged in'\n")
  let proxy := #[("HTTPS_PROXY", "http://relay.example:1")]
  let .ok (id, url) ← startSignIn root "acct-3" "pi" "user-1" pi proxy now launcher 10
    | check false "sign-in starts"; return
  check (url == "https://accounts.google.com/o/oauth2/v2/auth?client_id=x&state=S1&nonce=n") s!"link: {url}"
  check ((← submitSignIn root id "user-2" "http://127.0.0.1:1/cb?code=c&state=S1" false now).isOk == false) "another user cannot finish it"
  check ((← submitSignIn root id "user-1" "http://127.0.0.1:1/cb?code=c&state=WRONG" false now).isOk == false) "a wrong paste is refused"
  check ((← signInStatus id "user-1" false) == some ("waiting", "")) "after a wrong paste the sign-in still waits"
  let connected ← IO.mkRef false
  check (match ← submitSignIn root id "user-1" "http://127.0.0.1:1/cb?code=c&state=S1" false now 10 (connected.set true) with
    | .ok phase => phase == "completing" | .error _ => false) "the paste is answered at once: completing"
  check ((← awaitSignIn id "user-1") == some ("completed", "Connected")) "the sign-in completes in the background"
  check (← connected.get) "the completion is reported"
  check (match ← submitSignIn root id "user-1" "http://127.0.0.1:1/cb?code=c&state=S1" false now 10 with
    | .ok phase => phase == "completed" | .error _ => false) "a second paste answers the phase"
  let .ok sealed ← OrbCore.Managed.openPlanLogin root (slotOf "acct-3" "pi") | check false "signed-in login sealed"
  check (hasSub sealed "\"s1\"") "the harness's sign-in is kept"
  check (hasLogin (← load root) "acct-3" "pi") "the account shows the sign-in"
  check (!(← System.FilePath.pathExists s!"{root}/google-ai-plan/sign-in/{id}")) "the sign-in directory is removed"
  -- A harness that fails says why, without any address.
  let .ok (id2, _) ← startSignIn root "acct-3" "pi" "user-1" pi #[] now launcher 10 | check false "second sign-in"; return
  discard <| submitSignIn root id2 "user-1" "http://127.0.0.1:1/cb?code=c&state=S1" false now 10
  match ← awaitSignIn id2 "user-1" with
  | some ("failed", e) => check (e == "Failed: no VPN proxy") s!"failure line: {e}"
  | other => check false s!"a sign-in without its VPN exit fails: {other}"
  -- An expired sign-in is gone: its status, its paste and its process.
  let .ok (id3, _) ← startSignIn root "acct-3" "pi" "user-1" pi #[] now launcher 10 | check false "third sign-in"; return
  sweepSignIns (now + signInTtlSecs)
  check ((← signInStatus id3 "user-1" false).isNone) "an expired sign-in has no status"
  check ((← submitSignIn root id3 "user-1" "http://127.0.0.1:1/cb?code=c&state=S1" false now).isOk == false) "an expired sign-in takes no paste"
  check ((← signInStatus "no-such-id" "user-1" false).isNone) "an unknown id has no status"

private def relayTests : IO Unit := do
  check (OrbCore.AccountVpnRelay.httpProxyUrl "socks5h://u:p@10.0.0.1:1080" == "http://u:p@10.0.0.1:1080") "http proxy url"
  let cred := OrbBin.PosixExt.base64Encode "antigravity%2Facct-1:abc123".toUTF8
  let head := s!"CONNECT generativelanguage.googleapis.com:443 HTTP/1.1\r\nHost: generativelanguage.googleapis.com:443\r\nProxy-Authorization: Basic {cred}\r\n\r\n"
  check (OrbCore.AccountVpnRelay.parseConnect? head == some ("generativelanguage.googleapis.com", 443, "antigravity/acct-1", "abc123"))
    "CONNECT with Basic credential"
  check (OrbCore.AccountVpnRelay.parseConnect? "CONNECT host:443 HTTP/1.1\r\n\r\n" == none) "CONNECT without credential"
  check (OrbCore.AccountVpnRelay.parseConnect? "GET http://x/ HTTP/1.1\r\n\r\n" == none) "not CONNECT"

def run : IO Unit := do
  OrbBin.GoogleAiPlan.selfTest
  choiceTests
  relayTests
  let tmp := s!"/tmp/orb-google-ai-plan-test-{← OrbBin.PosixExt.newUuidV4}"
  IO.FS.createDirAll tmp
  try
    let root := s!"{tmp}/root"
    IO.FS.createDirAll root
    lendTests root
    failoverTests root
    expiredOpenCodeTests root
    hostTurnTests root tmp
    nodeCommandTests tmp
    versionGuardTests tmp
    signInTests root tmp
  finally
    try IO.FS.removeDirAll tmp catch _ => pure ()

end OrbCore.GoogleAiPlanAccountsTests
