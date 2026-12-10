/-
  OrbBin.GoogleAiPlan: the Google AI Ultra plan in third-party coding apps, a Google pilot that
  runs through 9 January 2027 with its own monthly allowance (separate from the Gemini app,
  AI Studio and Antigravity limits). See `docs/harnesses/google-ai-plan.md`.

  Orb uses it only through the official harnesses, on the computer where the user signed in:
  OpenCode >= 2.5.1 (provider `google-ai-plan`) and Pi >= 1.9.0 (provider `google-ai-ultra`).
  Google forbids proxies, so a plan model never goes through Core's router or another relay:
  Orb passes the model to the harness, which talks to Google itself with its own sign-in, and Orb
  never reads, copies or forwards the plan token. Everything Orb knows about the plan here comes
  from the harness: whether it is signed in, and the errors its turns end with.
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

/-- The harness's own provider for the plan; `none` for a harness without it. -/
def providerFor? : String → Option String
  | "opencode" => some "google-ai-plan"
  | "pi" => some "google-ai-ultra"
  | _ => none

/-- The harness command that signs in to the plan (interactive: a browser and a terminal). -/
def loginCommand? : String → Option String
  | "opencode" => some "opencode auth login google-ai-plan --method google"
  | "pi" => some "pi auth login google-ai-ultra"
  | _ => none

private def hasSub (s pat : String) : Bool := (s.splitOn pat).length > 1

/-- A model of the plan, in either harness's namespace. -/
def isPlanModel (model : String) : Bool :=
  let m := model.trimAscii.toString
  m.startsWith "google-ai-plan/" || m.startsWith "google-ai-ultra/"

/-- The plan's models as `harness` names them, with picker labels. -/
def modelIds (harness : String) : Array (String × String) :=
  match providerFor? harness with
  | some p => models.map fun (id, label) => (s!"{p}/{id}", s!"{label} · Google AI Ultra plan")
  | none => #[]

/-- Why a turn may not run `model` on `harness`, or `none` when it may. A plan model runs only in
    the harness that names it that way, on this computer's own sign-in (never Core's accounts or
    router), and only until the pilot ends. -/
def refusal? (harness model : String) (onCoreAccounts : Bool) (nowEpoch : Nat) : Option String :=
  if !isPlanModel model then none
  else if nowEpoch ≥ pilotEndEpoch then
    some "Google's AI Ultra plan pilot for third-party apps ended on 9 January 2027."
  else
    match providerFor? harness with
    | none => some s!"Google AI Ultra plan models run only in OpenCode or Pi, not {harness}."
    | some p =>
      if !model.trimAscii.toString.startsWith (p ++ "/") then
        some s!"In this harness the Google AI Ultra plan models are named {p}/…"
      else if onCoreAccounts then
        some ("Google AI Ultra plan models run only with this computer's own sign-in: Google does " ++
          "not allow them through Orb's router. Choose this computer's account for this harness.")
      else none

/-- What a plan turn's end says about the plan on this computer. -/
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

/-- The plan status a finished plan turn reports, from the error it ended with (`none`: success).
    `none` when the error says nothing about the plan (a burst limit the harness retried, a network
    error, a model not on the plan): the status then stays as it was. Matches the messages of
    OpenCode 2.5.1 (`plugin/provider/google-ai-plan.ts`) and Pi 1.9.0
    (`api/google-interactions-errors.ts`, `auth/oauth/google-ai-ultra.ts`). -/
def classify? (err? : Option String) : Option (Status × String) :=
  match err? with
  | none => some (.ok, "")
  | some e =>
    let l := e.toLower
    if hasSub l "monthly" && hasSub l "allowance" then some (.monthly, resetHint e)
    else if hasSub l "sign-in is no longer valid" || hasSub l "sign-in expired" ||
        hasSub l "run /connect" || hasSub l "run /login" then some (.reconnect, "")
    else if hasSub l "have an eligible" then some (.ineligible, "")
    else if hasSub l "plan is currently unavailable" || hasSub l "service_disabled" then some (.ended, "")
    else none

/-- Pi's own check of its plan sign-in (`pi auth check --provider google-ai-ultra --no-refresh`,
    Pi >= 1.9.0): `"ready"`, `"invalid"` (signed in, but Google no longer accepts it) or
    `"not_ready"`. Pi prints only the status; Orb never reads the credential. -/
def piAuthState (binPath : String) : IO String := do
  if binPath.trimAscii.toString.isEmpty then return "not_ready"
  match ← (IO.Process.output {
      cmd := binPath, args := #["auth", "check", "--provider", "google-ai-ultra", "--json", "--no-refresh"]
      env := #[("CI", some "1"), ("NO_COLOR", some "1")] }).toBaseIO with
  | .error _ => return "not_ready"
  | .ok out =>
    match parse out.stdout.trimAscii.toString with
    | .ok v =>
      match v.fieldStr? "status" with
      | some "ready" => return "ready"
      | some "invalid" => return "invalid"
      | _ => return "not_ready"
    | .error _ => return "not_ready"

/-- OpenCode holds a plan sign-in: `opencode auth list` (>= 2.5.1) names the plan's integration. -/
def openCodeSignedIn (binPath : String) : IO Bool := do
  if binPath.trimAscii.toString.isEmpty then return false
  match ← (IO.Process.output {
      cmd := binPath, args := #["auth", "list"]
      env := #[("CI", some "1"), ("NO_COLOR", some "1")] }).toBaseIO with
  | .error _ => return false
  | .ok out =>
    if out.exitCode != 0 then return false
    let l := (out.stdout ++ out.stderr).toLower
    return hasSub l "google-ai-plan" || hasSub l "google ai ultra"

/-- One harness's plan row for the desktop: sign-in, the last status a turn reported and when. -/
def statusRow (harness : String) (signedIn : Bool) (status : Option (Status × String × Nat))
    (nowEpoch : Nat) : JVal :=
  let (st, detail, statusAt) := status.getD (.ok, "", 0)
  JVal.obj #[
    ("harness", .str harness),
    ("provider", .str ((providerFor? harness).getD "")),
    ("signed_in", .bool signedIn),
    ("status", .str (if nowEpoch ≥ pilotEndEpoch then Status.ended.key else st.key)),
    ("detail", .str detail),
    ("status_at", JVal.nat statusAt),
    ("login_command", .str ((loginCommand? harness).getD "")),
    ("pilot_end", JVal.nat pilotEndEpoch),
    ("models", .arr (if signedIn && nowEpoch < pilotEndEpoch then
      (modelIds harness).map fun (id, label) => .arr #[.str id, .str label] else #[]))
  ]

def selfTest : IO Unit := do
  let now := 1797000000
  unless isPlanModel "google-ai-plan/gemini-4-carbon" && isPlanModel "google-ai-ultra/gemini-4-neon" &&
      !isPlanModel "orb/builtin/smart" && !isPlanModel "google/gemini-4-carbon" do
    throw (IO.userError "GoogleAiPlan: isPlanModel")
  unless refusal? "opencode" "google-ai-plan/gemini-4-carbon" false now == none &&
      refusal? "pi" "google-ai-ultra/gemini-4-neon" false now == none &&
      (refusal? "pi" "google-ai-ultra/gemini-4-neon" true now).isSome &&
      (refusal? "opencode" "google-ai-ultra/gemini-4-neon" false now).isSome &&
      (refusal? "codex" "google-ai-plan/gemini-4-carbon" false now).isSome &&
      (refusal? "pi" "google-ai-ultra/gemini-4-neon" false pilotEndEpoch).isSome &&
      refusal? "pi" "orb/builtin/smart" true now == none do
    throw (IO.userError "GoogleAiPlan: refusal?")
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
  unless (modelIds "pi").map (·.1) == #["google-ai-ultra/gemini-4-hydrogen", "google-ai-ultra/gemini-4-neon",
      "google-ai-ultra/gemini-4-carbon", "google-ai-ultra/gemini-3.5-flash-lite"] && (modelIds "codex").isEmpty do
    throw (IO.userError "GoogleAiPlan: modelIds")
  let row := statusRow "pi" true (some (.monthly, "3d", 5)) pilotEndEpoch
  unless row.fieldStr? "status" == some "ended" && (row.fieldArr? "models").map (·.size) == some 0 do
    throw (IO.userError "GoogleAiPlan: statusRow after the pilot")

end OrbBin.GoogleAiPlan
