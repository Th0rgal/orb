/-
  OrbBin.GoogleAiPlan: the Google AI Ultra plan in third-party coding apps, a Google pilot that
  runs through 9 January 2027 with its own monthly allowance (separate from the Gemini app,
  AI Studio and Antigravity limits). See `docs/harnesses/google-ai-plan.md`.

  Orb uses it only through the official harnesses: OpenCode >= 2.5.1 (provider `google-ai-plan`)
  and Pi >= 1.9.0 (provider `google-ai-ultra`). Each sign-in is the harness's own (its Google
  client, PKCE, a DPoP-bound refresh token), made on Core with the harness's own login command
  and kept sealed per Antigravity account (`OrbCore.GoogleAiPlanAccounts`). A turn borrows it on
  the machine that runs the harness; requests go from the harness straight to Google, never
  through Core's router. This module holds what Core, nodes and `orb-locald` share: the models,
  the providers, the login command and its output, the credential shapes, and the reading of a
  plan turn's error.
-/
import Std
import OrbBin.Json

namespace OrbBin.GoogleAiPlan

open OrbBin.Json

/-- 2027-01-10T00:00:00Z: Google's pilot runs through 9 January 2027. -/
def pilotEndEpoch : Nat := 1799539200

/-- The plan's models (both harnesses offer the same four). -/
def models : Array (String × String) := #[
  ("gemini-4-hydrogen", "Gemini 4 Hydrogen"),
  ("gemini-4-neon", "Gemini 4 Neon"),
  ("gemini-4-carbon", "Gemini 4 Carbon"),
  ("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite")
]

/-- The harnesses that run the plan. -/
def harnesses : Array String := #["opencode", "pi"]

/-- The harness's own provider for the plan; `none` for a harness without it. -/
def providerFor? : String → Option String
  | "opencode" => some "google-ai-plan"
  | "pi" => some "google-ai-ultra"
  | _ => none

/-- The oldest release of the harness that has the plan. -/
def minVersion : String → List Nat
  | "opencode" => [2, 5, 1]
  | "pi" => [1, 9, 0]
  | _ => []

/-- Display name of a plan harness. -/
def harnessName : String → String
  | "opencode" => "OpenCode"
  | "pi" => "Pi"
  | h => h

/-- The harness's own plan sign-in, run in a terminal: it prints Google's link and then reads the
    final redirect address (the browser is elsewhere, so its loopback page cannot load). OpenCode
    runs its own private server (`--standalone`) instead of a shared background service, so the
    sign-in lands in the data directory Orb gave it. -/
def signInArgs? : String → Option (Array String)
  | "opencode" => some #["auth", "login", "google-ai-plan", "--method", "google", "--standalone"]
  | "pi" => some #["auth", "login", "google-ai-ultra", "--no-browser"]
  | _ => none

private def hasSub (s pat : String) : Bool := (s.splitOn pat).length > 1

/-- A model of the plan, in either harness's namespace. -/
def isPlanModel (model : String) : Bool :=
  let m := model.trimAscii.toString
  m.startsWith "google-ai-plan/" || m.startsWith "google-ai-ultra/"

/-- The model id without the harness's provider (`gemini-4-neon`). -/
def bareModel (model : String) : String :=
  let m := model.trimAscii.toString
  match m.splitOn "/" with
  | _ :: rest@(_ :: _) => String.intercalate "/" rest
  | _ => m

/-- The plan's models as `harness` names them, with picker labels. -/
def modelIds (harness : String) : Array (String × String) :=
  match providerFor? harness with
  | some p => models.map fun (id, label) => (s!"{p}/{id}", s!"{label} · Google AI Ultra plan")
  | none => #[]

/-- Why a turn may not run `model` on `harness`, or `none` when it may: a plan model runs only in
    the harness that names it that way, and only until the pilot ends. -/
def refusal? (harness model : String) (nowEpoch : Nat) : Option String :=
  if !isPlanModel model then none
  else if nowEpoch ≥ pilotEndEpoch then
    some "Google's AI Ultra plan pilot for third-party apps ended on 9 January 2027."
  else
    match providerFor? harness with
    | none => some s!"Google AI Ultra plan models run only in OpenCode or Pi, not {harness}."
    | some p =>
      if !model.trimAscii.toString.startsWith (p ++ "/") then
        some s!"In this harness the Google AI Ultra plan models are named {p}/…"
      else if !models.any (·.1 == bareModel model) then
        some "Choose a model offered by the Google AI Ultra plan."
      else none

/-- A local turn must consume the exact route it requested, including the
    harness-specific provider namespace. A grant for another turn is unusable. -/
def matchesLocalGrant (mission harness model : String) (grant : JVal) : Bool :=
  grant.fieldStr? "mission_id" == some mission &&
  grant.fieldStr? "harness" == some harness.trimAscii.toString.toLower &&
  grant.fieldStr? "model" == some model.trimAscii.toString &&
  (grant.fieldStr? "account_id").any fun id => !id.trimAscii.isEmpty

/-- What a plan turn's end says about the plan sign-in it ran on. -/
inductive Status where
  | ok
  | monthly
  | reconnect
  | ineligible
  | ended
  deriving BEq, Repr, Inhabited

def Status.key : Status → String
  | .ok => "ok"
  | .monthly => "monthly_used"
  | .reconnect => "reconnect"
  | .ineligible => "not_eligible"
  | .ended => "ended"

def Status.ofKey? : String → Option Status
  | "ok" => some .ok
  | "monthly_used" => some .monthly
  | "reconnect" => some .reconnect
  | "not_eligible" => some .ineligible
  | "ended" => some .ended
  | _ => none

/-- "12 days" from "... resets in 12 days. ..." or "(resets in 3d 4h)"; empty when absent. -/
def resetHint (err : String) : String :=
  match (err.toLower.splitOn "resets in ").drop 1 |>.head? with
  | none => ""
  | some rest => ((rest.takeWhile (fun c => c != '.' && c != ')' && c != '\n')).toString).trimAscii.toString

private def unitSecs (u : String) : Nat :=
  if u.startsWith "mo" then 30 * 86400
  else if u.startsWith "w" then 7 * 86400
  else if u.startsWith "d" then 86400
  else if u.startsWith "h" then 3600
  else if u.startsWith "m" then 60
  else 0

/-- Seconds until the allowance resets, from `resetHint` ("12 days", "3d 4h", "5 hours"); a day
    when the hint says nothing usable. -/
def resetSecs (hint : String) (fallback : Nat := 86400) : Nat :=
  let words := ((hint.toLower.replace "," " ").splitOn " ").filter (!·.isEmpty)
  let step := fun (acc : Nat × Option Nat) (tok : String) =>
    let digits := (tok.takeWhile Char.isDigit).toString
    let rest := (tok.drop digits.length).toString
    match digits.toNat?, acc.2 with
    | some n, _ => if rest.isEmpty then (acc.1, some n) else (acc.1 + n * unitSecs rest, none)
    | none, some n => (acc.1 + n * unitSecs tok, none)
    | none, none => (acc.1, none)
  let total := (words.foldl step (0, none)).1
  if total == 0 then fallback else total

/-- The plan status a finished plan turn reports, from the error it ended with (`none`: success).
    `none` when the error says nothing about the plan (a burst limit the harness retried, a network
    error, a model not on the plan): the status then stays as it was. Matches the messages of
    OpenCode 2.5.1 (`plugin/provider/google-ai-plan.ts`) and Pi 1.9.0
    (`api/google-interactions-errors.ts`, `auth/oauth/google-ai-ultra.ts`). -/
def classify? (err? : Option String) : Option (Status × String) :=
  match err? with
  | none => some (.ok, "")
  | some e =>
    let l := e.trimAscii.toString.toLower
    let bare := if l.startsWith "error:" then (l.drop 6).toString.trimAscii.toString else l
    -- Match the two provider refusals, not words occurring independently in
    -- diagnostic text (even "refused" contains "used").
    if hasSub l "you've reached your monthly google ai ultra allowance" ||
        hasSub l "monthly google ai ultra allowance reached" then
      some (.monthly, resetHint e)
    else if hasSub l "sign-in is no longer valid" || hasSub l "sign-in expired" ||
        hasSub l "run /connect" || hasSub l "run /login" ||
        hasSub l "provider authentication required" || hasSub l "authentication required for provider" ||
        bare == "authentication required" || hasSub l "provider not connected" ||
        hasSub l "provider is not connected" || bare == "not connected" ||
        bare == "google-ai-plan: not connected" || bare == "google-ai-ultra: not connected" ||
        hasSub l "not signed in" || hasSub l "not authenticated" ||
        hasSub l "invalid_grant" || hasSub l "unauthorized" then
      some (.reconnect, "")
    else if hasSub l "have an eligible" then some (.ineligible, "")
    else if hasSub l "plan is currently unavailable" || hasSub l "service_disabled" then some (.ended, "")
    else none

/-- A turn's end that takes its sign-in out of rotation (monthly allowance used, sign in again,
    not eligible), so the same turn can run on another account's sign-in. The pilot's end is not:
    no other account has the plan then. -/
def switchesAccount (err? : Option String) : Bool :=
  match classify? err? with
  | some (.monthly, _) | some (.reconnect, _) | some (.ineligible, _) => true
  | _ => false

/-! ## The harness's sign-in and its credential -/

/-- The value of `key` in a URL's query string. -/
def queryParam? (url key : String) : Option String :=
  let query := match url.splitOn "?" with
    | _ :: rest@(_ :: _) => String.intercalate "?" rest
    | _ => ""
  let query := (query.takeWhile (· != '#')).toString
  (query.splitOn "&").findSome? fun kv =>
    match kv.splitOn "=" with
    | k :: v@(_ :: _) => if k == key then some (String.intercalate "=" v) else none
    | _ => none

private def urlChar (c : Char) : Bool :=
  c.toNat > 32 && c.toNat < 127 && c != '"' && c != '\'' && c != '<' && c != '>' && c != '\\'

/-- Google's sign-in link in what the harness's login printed: the first
    `https://accounts.google.com/` address, up to the first character no URL holds. -/
def signInUrl? (out : String) : Option String :=
  match (out.splitOn "https://accounts.google.com/").drop 1 |>.head? with
  | none => none
  | some rest =>
    let tail := (rest.takeWhile urlChar).toString
    if tail.isEmpty || (queryParam? tail "state").isNone then none
    else some ("https://accounts.google.com/" ++ tail)

/-- The address the user pasted, when it is the harness's loopback redirect for the sign-in that
    printed `authUrl` (same `state`, a `code`) and safe to type into its terminal: one line of
    plain URL characters. The harness checks the state again itself. -/
def acceptRedirect? (authUrl pasted : String) : Option String :=
  let p := pasted.trimAscii.toString
  let state := (queryParam? authUrl "state").getD ""
  if p.isEmpty || p.length > 4096 || state.isEmpty || !p.all urlChar then none
  else if !(p.startsWith "http://127.0.0.1:" || p.startsWith "http://localhost:") then none
  else if queryParam? p "state" != some state then none
  else if ((queryParam? p "code").getD "").isEmpty then none
  else some p

/-- Pi's plan sign-in in its `auth.json` (`{"google-ai-ultra": {"type": "oauth", ...}}`), when it
    holds a refresh token. -/
def piLogin? (authJson : String) : Option JVal := do
  let v ← (parse authJson).toOption
  let entry ← v.field? "google-ai-ultra"
  let refresh ← entry.fieldStr? "refresh"
  if refresh.isEmpty then none else some entry

/-- OpenCode's plan sign-in as `opencode auth export google-ai-plan` prints it (what
    `opencode auth import` reads back), when it holds anything. -/
def openCodeLogin? (out : String) : Option String :=
  match parse out.trimAscii.toString with
  | .ok (.arr xs) => if xs.isEmpty then none else some (renderCompact (.arr xs))
  | .ok (.obj kvs) => if kvs.isEmpty then none else some (renderCompact (.obj kvs))
  | _ => none

/-- The sign-in Core keeps for `harness`, from what the harness wrote: Pi's `auth.json` or
    OpenCode's export. -/
def loginOf? (harness raw : String) : Option String :=
  match harness with
  | "pi" => (piLogin? raw).map renderCompact
  | "opencode" => openCodeLogin? raw
  | _ => none

/-- The file a turn gives the harness for a kept sign-in: Pi's `auth.json` holding only that
    entry, or OpenCode's export to import. -/
def loginFile? (harness login : String) : Option String :=
  match harness with
  | "pi" => (parse login).toOption.map fun entry => renderCompact (.obj #[("google-ai-ultra", entry)])
  | "opencode" => openCodeLogin? login
  | _ => none

/-- OpenCode's private directories for one plan turn or sign-in: its data (where the sign-in
    lives), config and state stay in `dir`; its cache is `cacheDir`. `OPENCODE_CONFIG_CONTENT`
    keeps Orb's router configuration out: plan models are OpenCode's own provider. Every OpenCode
    command on it runs `--standalone` (its own server, not a shared background service). -/
def openCodeEnv (dir cacheDir : String) : Array (String × String) :=
  #[("XDG_DATA_HOME", s!"{dir}/data"), ("XDG_CONFIG_HOME", s!"{dir}/config"),
    ("XDG_STATE_HOME", s!"{dir}/state"), ("XDG_CACHE_HOME", cacheDir), ("OPENCODE_CONFIG_CONTENT", "{}")]

/-- The version a harness's `--version` printed (`opencode v2.5.1`, `1.9.0`). -/
def parseVersion? (out : String) : Option (List Nat) :=
  ((out.replace "\n" " ").splitOn " ").findSome? fun tok =>
    let t := (tok.trimAscii.toString.dropWhile (· == 'v')).toString
    let parts := t.splitOn "."
    if parts.length ≥ 2 && parts.all (fun p => !p.isEmpty && p.all Char.isDigit) then
      some (parts.map String.toNat!)
    else none

/-- `version ≥ min`, component by component (a missing component is 0). -/
def versionAtLeast : List Nat → List Nat → Bool
  | _, [] => true
  | [], b :: bs => b == 0 && versionAtLeast [] bs
  | a :: as, b :: bs => if a != b then a > b else versionAtLeast as bs

/-- When `model` is a Google AI Ultra plan model, returns the canonical plan harness
    (`"opencode"` or `"pi"`) whose minimum CLI version a target machine must advertise. -/
def planHarnessFor? (backend model : String) : Option String :=
  if !isPlanModel model then none
  else
    let b := backend.trimAscii.toString.toLower
    if harnesses.contains b then some b
    else if model.trimAscii.toString.startsWith "google-ai-plan/" then some "opencode"
    else if model.trimAscii.toString.startsWith "google-ai-ultra/" then some "pi"
    else none

/-- Whether a node's heartbeat `cli_versions` JSON object advertises a harness release able to
    run a Google AI Ultra plan turn (`pi >= 1.9.0`, or `opencode-v2 >= 2.5.1` / `opencode >= 2.5.1`). -/
def cliVersionsSupportPlan (harness : String) (cliVersions : JVal) : Bool :=
  let h := harness.trimAscii.toString.toLower
  let want := minVersion h
  if want.isEmpty then false
  else
    let satisfies (key : String) : Bool :=
      match cliVersions.fieldStr? key >>= parseVersion? with
      | some v => versionAtLeast v want
      | none => false
    if h == "opencode" then satisfies "opencode-v2" || satisfies "opencode"
    else satisfies h

/-- Plain text of terminal output: escape sequences and carriage returns removed. -/
def plainText (s : String) : String := Id.run do
  let mut out : Array Char := #[]
  let mut esc := false
  for c in s.toList do
    if esc then
      if c.isAlpha || c == '~' then esc := false
    else if c.toNat == 27 then esc := true
    else if c == '\r' then pure ()
    else if c.toNat ≥ 32 || c == '\n' then out := out.push c
  return String.ofList out.toList

/-- Why a harness's sign-in failed, from its output: its last line that says so, without any
    address (an address may carry the sign-in's state). -/
def failureLine (out : String) : String :=
  let lines := ((plainText out).splitOn "\n").map (·.trimAscii.toString)
  let says := fun (l : String) =>
    let low := l.toLower
    !l.isEmpty && !hasSub low "http" && (hasSub low "fail" || hasSub low "error" || hasSub low "denied" || hasSub low "mismatch")
  match (lines.filter says).getLast? with
  | some l => (l.take 240).toString
  | none => "The sign-in did not finish."

/-- True when a routing chain entry names a Google AI Ultra plan provider (`google-ai-plan` or `google-ai-ultra`). -/
def isPlanProviderId (providerId : String) : Bool :=
  let p := providerId.trimAscii.toString.toLower
  p == "google-ai-plan" || p == "google-ai-ultra"

/-- Qualify a bare Google AI Ultra plan model id (e.g. `"gemini-4-neon"`) for `harness` (`pi` or `opencode`). -/
def qualifiedPlanModel? (harness rawModelId : String) : Option String :=
  let bare :=
    let m := rawModelId.trimAscii.toString
    if m.startsWith "google-ai-plan/" then (m.drop 15).toString
    else if m.startsWith "google-ai-ultra/" then (m.drop 16).toString
    else m
  if !models.any (·.1 == bare) then none
  else
    match harness.trimAscii.toString.toLower with
    | "pi" => some s!"google-ai-ultra/{bare}"
    | "opencode" => some s!"google-ai-plan/{bare}"
    | _ => none

/-- Extract the Google AI Ultra plan bare model id configured as the FIRST entry of a routing
    chain (`entriesJson`). Only promotes ahead of routed models when the plan entry is first
    (index 0) so moving it to 2nd+ or removing it in Routing Settings is respected. If no chain
    array exists yet (`entriesJson` is empty/unparseable) for `builtin/smart`, defaults to
    `"gemini-4-neon"`. -/
def chainPlanModelId? (chainId entriesJson : String) : Option String := Id.run do
  let cid :=
    let c := chainId.trimAscii.toString
    if c.startsWith "orb/" then (c.drop 4).toString else c
  match parse entriesJson with
  | .ok (.arr items) =>
    match items[0]? with
    | some it =>
      let prov := ((it.fieldStr? "provider_id").orElse (fun _ => it.fieldStr? "provider")).getD ""
      if isPlanProviderId prov then
        let mdl := ((it.fieldStr? "model_id").orElse (fun _ => it.fieldStr? "modelId")).getD ""
        let bare :=
          if mdl.startsWith "google-ai-plan/" then (mdl.drop 15).toString
          else if mdl.startsWith "google-ai-ultra/" then (mdl.drop 16).toString
          else mdl.trimAscii.toString
        if models.any (·.1 == bare) then
          return some bare
      return none
    | none => return none
  | _ =>
    if cid == "builtin/smart" || cid == "default" || cid.isEmpty then
      return some "gemini-4-neon"
    return none

def selfTest : IO Unit := do
  let now := 1797000000
  unless isPlanModel "google-ai-plan/gemini-4-carbon" && isPlanModel "google-ai-ultra/gemini-4-neon" &&
      !isPlanModel "orb/builtin/smart" && !isPlanModel "google/gemini-4-carbon" do
    throw (IO.userError "GoogleAiPlan: isPlanModel")
  unless bareModel "google-ai-ultra/gemini-4-neon" == "gemini-4-neon" && bareModel "gemini-4-neon" == "gemini-4-neon" do
    throw (IO.userError "GoogleAiPlan: bareModel")
  unless refusal? "opencode" "google-ai-plan/gemini-4-carbon" now == none &&
      refusal? "pi" "google-ai-ultra/gemini-4-neon" now == none &&
      (refusal? "opencode" "google-ai-ultra/gemini-4-neon" now).isSome &&
      (refusal? "codex" "google-ai-plan/gemini-4-carbon" now).isSome &&
      (refusal? "pi" "google-ai-ultra/gemini-4-neon" pilotEndEpoch).isSome &&
      (refusal? "pi" "google-ai-ultra/gpt-6.3-astra" now).isSome &&
      (refusal? "opencode" "google-ai-plan/" now).isSome &&
      refusal? "pi" "orb/builtin/smart" now == none do
    throw (IO.userError "GoogleAiPlan: refusal?")
  let grant := JVal.obj #[("mission_id", .str "m"), ("harness", .str "pi"),
    ("model", .str "google-ai-ultra/gemini-4-neon"), ("account_id", .str "a")]
  unless matchesLocalGrant "m" "pi" "google-ai-ultra/gemini-4-neon" grant &&
      matchesLocalGrant "m" " Pi " " google-ai-ultra/gemini-4-neon " grant &&
      !matchesLocalGrant "other" "pi" "google-ai-ultra/gemini-4-neon" grant &&
      !matchesLocalGrant "m" "opencode" "google-ai-ultra/gemini-4-neon" grant &&
      !matchesLocalGrant "m" "pi" "google-ai-ultra/gemini-4-carbon" grant do
    throw (IO.userError "GoogleAiPlan: local grant identity")
  for err in #["transport: socket not connected", "HTTP 407 Proxy authentication required",
      "429 Too Many Requests", "503 could not read monthly allowance",
      "Connection refused while reading monthly Google AI Ultra allowance",
      "Monthly Google AI Ultra allowance not reached",
      "Monthly allowance used: 2%", "retry limit exceeded fetching monthly allowance"] do
    unless (classify? (some err)).isNone && !switchesAccount (some err) do
      throw (IO.userError "GoogleAiPlan: a transient failure must leave the plan sign-in alone")
  let oc := "You've reached your monthly Google AI Ultra allowance in third-party apps. It resets in 12 days. Switch to a Gemini API key (https://aistudio.google.com/apikey) or wait for it to reset."
  let pi := "Monthly Google AI Ultra allowance reached (resets in 3d 4h). Use a Gemini API key until then."
  unless classify? (some oc) == some (.monthly, "12 days") && classify? (some pi) == some (.monthly, "3d 4h") &&
      classify? (some "Your Google AI Ultra plan sign-in is no longer valid. Run /login to sign in again.") == some (.reconnect, "") &&
      classify? (some "Your Google AI Ultra plan sign-in expired. Run /connect to sign in with Google again.") == some (.reconnect, "") &&
      classify? (some "Your Google account doesn't have an eligible Google AI Ultra plan.") == some (.ineligible, "") &&
      classify? (some "The Google AI Ultra plan is currently unavailable in Pi.") == some (.ended, "") &&
      classify? (some "gemini-4-carbon is not available on the Google AI Ultra plan. Choose another model.") == none &&
      classify? (some "Couldn't reach Google. Check your connection and try again.") == none &&
      classify? none == some (.ok, "") do
    throw (IO.userError "GoogleAiPlan: classify?")
  unless switchesAccount (some oc) && switchesAccount (some "Your Google account doesn't have an eligible Google AI Ultra plan.") &&
      !switchesAccount none && !switchesAccount (some "The Google AI Ultra plan is currently unavailable in Pi.") &&
      !switchesAccount (some "Couldn't reach Google.") do
    throw (IO.userError "GoogleAiPlan: switchesAccount")
  unless resetSecs "12 days" == 12 * 86400 && resetSecs "3d 4h" == 3 * 86400 + 4 * 3600 &&
      resetSecs "5 hours, 30 minutes" == 5 * 3600 + 30 * 60 && resetSecs "" == 86400 && resetSecs "soon" == 86400 do
    throw (IO.userError "GoogleAiPlan: resetSecs")
  unless (modelIds "pi").map (·.1) == #["google-ai-ultra/gemini-4-hydrogen", "google-ai-ultra/gemini-4-neon",
      "google-ai-ultra/gemini-4-carbon", "google-ai-ultra/gemini-3.5-flash-lite"] && (modelIds "codex").isEmpty do
    throw (IO.userError "GoogleAiPlan: modelIds")
  -- What Pi 1.9.0 and OpenCode 2.5.1 print under a pty (recorded 10 Dec 2026, ids shortened).
  let piOut := "Open this URL to sign in:\r\n  https://accounts.google.com/o/oauth2/v2/auth?client_id=x.apps.googleusercontent.com&redirect_uri=http%3A%2F%2F127.0.0.1%3A40175%2Foauth2callback&response_type=code&state=UpFo-wYs&nonce=E9Y\r\nRequests on the Google AI Ultra plan follow Google's Unpaid Services terms.\r\nContinue with Google in your browser. If the browser is on another machine, paste the final URL from its address bar here: (http://127.0.0.1:40175/oauth2callback): "
  let ocOut := "\x1b[?25l│\r\n●  https://accounts.google.com/o/oauth2/v2/auth?client_id=y&state=Ljcz0Go-tBCp&nonce=aSj\x1b[0m\r\n│\r\n◇  Waiting for authorization..."
  let piUrl := (signInUrl? piOut).getD ""
  unless piUrl.startsWith "https://accounts.google.com/o/oauth2/v2/auth?client_id=x" && piUrl.endsWith "nonce=E9Y" &&
      queryParam? piUrl "state" == some "UpFo-wYs" && (signInUrl? ocOut).bind (queryParam? · "state") == some "Ljcz0Go-tBCp" &&
      signInUrl? "Waiting for authorization..." == none do
    throw (IO.userError "GoogleAiPlan: signInUrl?")
  unless acceptRedirect? piUrl " http://127.0.0.1:40175/oauth2callback?code=4/0Ab&state=UpFo-wYs\n" ==
        some "http://127.0.0.1:40175/oauth2callback?code=4/0Ab&state=UpFo-wYs" &&
      acceptRedirect? piUrl "http://127.0.0.1:40175/oauth2callback?code=4/0Ab&state=other" == none &&
      acceptRedirect? piUrl "http://127.0.0.1:40175/oauth2callback?state=UpFo-wYs" == none &&
      acceptRedirect? piUrl "https://evil.example/cb?code=1&state=UpFo-wYs" == none &&
      acceptRedirect? piUrl "http://127.0.0.1:1/cb?code=1&state=UpFo-wYs\n/quit" == none do
    throw (IO.userError "GoogleAiPlan: acceptRedirect?")
  let auth := "{\"google-ai-ultra\":{\"type\":\"oauth\",\"access\":\"a\",\"refresh\":\"r\",\"expires\":1,\"dpopKey\":{\"kty\":\"EC\"}},\"other\":{\"type\":\"api\"}}"
  let some kept := loginOf? "pi" auth | throw (IO.userError "GoogleAiPlan: piLogin?")
  unless (parse ((loginFile? "pi" kept).getD "")).toOption.bind (·.field? "other") |>.isNone do
    throw (IO.userError "GoogleAiPlan: Pi's lent auth.json holds only the plan entry")
  unless (piLogin? ((loginFile? "pi" kept).getD "")).bind (·.fieldStr? "refresh") == some "r" &&
      loginOf? "pi" "{\"google-ai-ultra\":{\"type\":\"oauth\",\"refresh\":\"\"}}" == none &&
      loginOf? "opencode" "[]" == none && loginOf? "opencode" "[{\"id\":\"c1\"}]" == some "[{\"id\":\"c1\"}]" &&
      loginOf? "codex" auth == none do
    throw (IO.userError "GoogleAiPlan: loginOf?")
  unless (parseVersion? "opencode v2.5.1\n").map (versionAtLeast · (minVersion "opencode")) == some true &&
      (parseVersion? "1.19.3").map (versionAtLeast · (minVersion "opencode")) == some false &&
      (parseVersion? "1.9.0").map (versionAtLeast · (minVersion "pi")) == some true &&
      (parseVersion? "1.7.0").map (versionAtLeast · (minVersion "pi")) == some false &&
      parseVersion? "unknown" == none do
    throw (IO.userError "GoogleAiPlan: versions")
  let modernCli := JVal.obj #[("opencode", .str "1.19.3"), ("opencode-v2", .str "2.5.1"), ("pi", .str "1.9.0")]
  let oldCli := JVal.obj #[("opencode", .str "1.19.3"), ("pi", .str "1.7.0")]
  unless cliVersionsSupportPlan "pi" modernCli && cliVersionsSupportPlan "opencode" modernCli &&
      !cliVersionsSupportPlan "pi" oldCli && !cliVersionsSupportPlan "opencode" oldCli &&
      planHarnessFor? "pi" "google-ai-ultra/gemini-4-neon" == some "pi" &&
      planHarnessFor? "opencode" "google-ai-plan/gemini-4-carbon" == some "opencode" &&
      planHarnessFor? "pi" "builtin/smart" == none do
    throw (IO.userError "GoogleAiPlan: cliVersionsSupportPlan")
  unless failureLine "Open this URL\r\nFailed to log in to Google AI Ultra plan: Sign-in state mismatch\r\n" ==
        "Failed to log in to Google AI Ultra plan: Sign-in state mismatch" &&
      failureLine "error at http://127.0.0.1:1/?code=secret" == "The sign-in did not finish." do
    throw (IO.userError "GoogleAiPlan: failureLine")
  unless classify? (some "Authentication required: provider authentication required") == some (.reconnect, "") &&
      switchesAccount (some "Authentication required: provider authentication required") &&
      classify? (some "Provider not connected") == some (.reconnect, "") &&
      switchesAccount (some "Provider not connected") &&
      switchesAccount (some "Error: authentication required for provider") &&
      switchesAccount (some "Error: provider is not connected") &&
      switchesAccount (some "Error: authentication required") &&
      switchesAccount (some "Google-AI-Ultra: not connected") do
    throw (IO.userError "GoogleAiPlan: classify? ACP auth required")
  unless isPlanProviderId "google-ai-plan" && isPlanProviderId "google-ai-ultra" && !isPlanProviderId "minimax" &&
      qualifiedPlanModel? "pi" "gemini-4-neon" == some "google-ai-ultra/gemini-4-neon" &&
      qualifiedPlanModel? "opencode" "gemini-4-neon" == some "google-ai-plan/gemini-4-neon" &&
      qualifiedPlanModel? "codex" "gemini-4-neon" == none &&
      chainPlanModelId? "builtin/smart" "[{\"provider_id\":\"google-ai-plan\",\"model_id\":\"gemini-4-neon\"}]" == some "gemini-4-neon" &&
      chainPlanModelId? "builtin/smart" "[{\"provider_id\":\"minimax\",\"model_id\":\"MiniMax-M4\"},{\"provider_id\":\"google-ai-plan\",\"model_id\":\"gemini-4-neon\"}]" == none &&
      chainPlanModelId? "builtin/smart" "[{\"provider_id\":\"minimax\",\"model_id\":\"MiniMax-M4\"}]" == none &&
      chainPlanModelId? "builtin/smart" "" == some "gemini-4-neon" &&
      chainPlanModelId? "builtin/fast" "[{\"provider_id\":\"zai\",\"model_id\":\"glm-5-turbo\"}]" == none do
    throw (IO.userError "GoogleAiPlan: chainPlanModelId?")

end OrbBin.GoogleAiPlan
