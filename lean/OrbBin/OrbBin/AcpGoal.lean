/-
  OrbBin.AcpGoal: Pure, Kernel-Verifiable OpenCode ACP Goal State Machine & CLI Prompt Framing
  (`0 import Lean`, `0 sorryAx`).

  Shared leaf module imported by both `OrbBin.Spec` (for proofs) and `OrbBin.ClaudeControl`
  (for runtime execution) so there is a single source of truth for:
  - `/goal` prompt parsing (`parseGoalPrompt?`)
  - ACP wire prompt formatting (`formatAcpGoalPrompt`) — never forwards raw `/goal` (`#2286`)
  - Standalone completion marker detection (`hasAcpGoalCompletionMarker`)
  - Pure goal round transition (`AcpGoalDecision`, `stepAcpGoalRound`)
  - Typed CLI prompt argument binding (`bindFlagPromptArg`) — prevents flag-shaped prompts
    such as `-v` or `--model ...` from being parsed as CLI options (`#1981`).
-/
namespace OrbBin.AcpGoal

/-- Completion marker for OpenCode ACP Goal loops (matches `OrbCore.RemoteGoal.completionMarker`). -/
def acpGoalCompletionMarker : String := "<!-- GOAL_COMPLETE -->"

/-- Parse a `/goal` prefix. Returns `some ""` for an empty `/goal` and `some objective`
    when followed by whitespace + objective; returns `none` for non-goal prompts (`/goals`, plain text). -/
def parseGoalPrompt? (prompt : String) : Option String :=
  let t := prompt.trimAscii.toString
  if t == "/goal" then some ""
  else if t.startsWith "/goal" then
    let rest := (t.drop 5).toString
    match rest.toList.head? with
    | some c => if c == ' ' || c == '\t' || c == '\n' || c == '\r' then some rest.trimAscii.toString else none
    | none => some ""
  else none

/-- A standalone final `<!-- GOAL_COMPLETE -->` line outside a Markdown code fence. -/
def hasAcpGoalCompletionMarker (text : String) : Bool := Id.run do
  if text.utf8ByteSize < acpGoalCompletionMarker.utf8ByteSize then return false
  let lines := (text.trimAsciiEnd.toString.splitOn "\n").toArray
  let some last := lines.back? | return false
  if last != acpGoalCompletionMarker && last != acpGoalCompletionMarker ++ "\r" then return false
  let mut fence : Option (Char × Nat) := none
  for line in lines.pop do
    let rawChars := line.toList
    let leadingSpaces := (rawChars.takeWhile (· == ' ')).length
    if leadingSpaces <= 3 then
      let chars := rawChars.drop leadingSpaces
      for c in ['`', '~'] do
        let size := (chars.takeWhile (· == c)).length
        if size >= 3 then
          let rest := chars.drop size
          match fence with
          | none =>
            if c != '`' || !rest.any (· == '`') then
              fence := some (c, size)
          | some (opener, width) =>
            if c == opener && size >= width && rest.all Char.isWhitespace then
              fence := none
  return fence.isNone

/-- Format an OpenCode ACP Goal prompt so `opencode acp` executes a real turn instead of
    intercepting `/goal` as its async TUI slash command. -/
def formatAcpGoalPrompt (objective : String) (round : Nat) : String :=
  if round == 0 then
    "[Goal mode]\nObjective: " ++ objective ++
    "\n\nTake the next concrete step. Report progress during ongoing work. When the objective is fully achieved, give the final result once and end that same message with " ++
    acpGoalCompletionMarker ++ " on its own final line."
  else
    "[Goal mode — continuation " ++ toString (round + 1) ++ "]\nObjective: " ++ objective ++
    "\n\nContinue from your previous step. Take the next concrete step toward the objective. When the objective is fully achieved, give the final result once and end that same message with " ++
    acpGoalCompletionMarker ++ " on its own final line."

/-- Pure outcome of one completed OpenCode ACP Goal round. -/
inductive AcpGoalDecision where
  | continueNext (nextRound nextReqId : Nat) (nextPrompt : String)
  | finishOk
  | failClosed (reason : String)
  deriving Repr, BEq, DecidableEq

/-- Default error reason emitted when an OpenCode ACP Goal round produces neither text nor activity. -/
def acpGoalEmptyOutputError : String :=
  "OpenCode goal turn ended with empty output"

/-- Pure state-machine transition at the end of an OpenCode ACP Goal round:
    1. Stop cleanly when the user requested stop or ACP returned `stopReason = "cancelled"`.
    2. Fail closed when the round produced neither non-whitespace output nor tool activity.
    3. Finish cleanly when the completion marker appears on the standalone final line outside code fences.
    4. Finish cleanly when `round + 1 ≥ maxRounds` (hard continuation budget cap).
    5. Otherwise continue with `nextRound = round + 1`, `nextReqId = 100 + nextRound`,
       and `nextPrompt = formatAcpGoalPrompt objective nextRound`. -/
def stepAcpGoalRound
    (objective : String)
    (round maxRounds : Nat)
    (stopping : Bool)
    (stopReason roundText : String)
    (roundHadActivity : Bool) : AcpGoalDecision :=
  if stopping || stopReason == "cancelled" then
    .finishOk
  else if roundText.trimAscii.toString.isEmpty && !roundHadActivity then
    .failClosed acpGoalEmptyOutputError
  else if hasAcpGoalCompletionMarker roundText then
    .finishOk
  else if round + 1 >= maxRounds then
    .finishOk
  else
    let nextRound := round + 1
    .continueNext nextRound (100 + nextRound) (formatAcpGoalPrompt objective nextRound)

/-- Typed CLI prompt binding helper preventing flag-shaped prompts (e.g. `-v`, `--help`, `--model ...`)
    from being interpreted as standalone CLI flags:
    - Inline `=` flag prefix (e.g. `"--print="` for Antigravity `#1981`) emits `#[flag ++ prompt]`.
    - Empty flag emits `#["--", prompt]` (POSIX end-of-options separator).
    - Separate flag (e.g. `"--"`, `"-p"`, `"--prompt"`) emits `#[flag, prompt]`. -/
def bindFlagPromptArg (flag prompt : String) : Array String :=
  if flag.endsWith '=' then #[flag ++ prompt]
  else if flag.isEmpty then #["--", prompt]
  else #[flag, prompt]

end OrbBin.AcpGoal
