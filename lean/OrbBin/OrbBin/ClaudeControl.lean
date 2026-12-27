/-
  OrbBin.ClaudeControl: Shared Pure-Lean Warm Claude Code Bidirectional Stdio Control Driver,
  Permission Mode Protocol (`supervised` / `acceptEdits` / `auto` / `bypassPermissions`),
  Local CLI Harness Discovery (`local_agents_scan`, `local_claude_models`, `local_antigravity_models`),
  and Multi-Harness Execution Supervisor (`claudecode`, `codex`, `opencode`, `antigravity`, `grok`, `vibe`)
  (`0 import Lean`, `0 sorryAx`).
-/
import Std
import Orb.Kernel
import Orb.ErrorCode
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.GitWorkspace
import OrbBin.AcpGoal
import OrbBin.Redact
import OrbBin.OpenCodeCompaction
import OrbBin.GoogleAiPlan

namespace OrbBin.ClaudeControl

open OrbBin.Json
open OrbBin.PosixExt
open OrbBin.GitWorkspace
open OrbBin.AcpGoal

export OrbBin.AcpGoal (
  acpGoalCompletionMarker
  acpGoalEmptyOutputError
  parseGoalPrompt?
  hasAcpGoalCompletionMarker
  formatAcpGoalPrompt
  AcpGoalDecision
  stepAcpGoalRound
  bindFlagPromptArg
)

/-- Supported native Claude Code permission modes over stdio control protocol. -/
inductive ClaudePermissionMode where
  | supervised        -- CLI `"default"`, prompts via `can_use_tool` stdio for mutating/shell tools
  | acceptEdits       -- CLI `"acceptEdits"`, auto-approves file edits, prompts for shell/destructive
  | auto              -- CLI `"auto"`
  | bypassPermissions -- CLI `"bypassPermissions"` (`full-access`)
  | plan              -- CLI `"plan"`, read-only planning until `ExitPlanMode`
  deriving Repr, BEq, DecidableEq, Inhabited

/-- Parse UI/RPC permission mode string into `ClaudePermissionMode`. -/
def parsePermissionMode (raw : String) : ClaudePermissionMode :=
  match raw.trimAscii.toString with
  | "supervised" | "default" => .supervised
  | "acceptEdits" | "auto-edit" | "autoEdit" => .acceptEdits
  | "auto" => .auto
  | "plan" => .plan
  | "bypassPermissions" | "full-access" | "fullAccess" => .bypassPermissions
  | _ => .bypassPermissions

/-- Canonical CLI `--permission-mode` wire value for Claude Code. -/
def ClaudePermissionMode.toCliWire : ClaudePermissionMode → String
  | .supervised        => "default"
  | .acceptEdits       => "acceptEdits"
  | .auto              => "auto"
  | .bypassPermissions => "bypassPermissions"
  | .plan              => "plan"

/-- Canonical UI label key (`supervised`, `acceptEdits`, `auto`, `bypassPermissions`, `plan`). -/
def ClaudePermissionMode.toUiWire : ClaudePermissionMode → String
  | .supervised        => "supervised"
  | .acceptEdits       => "acceptEdits"
  | .auto              => "auto"
  | .bypassPermissions => "bypassPermissions"
  | .plan              => "plan"

/-- Reasoning effort a turn runs at when the mission has none set. The one definition every
    dispatch path reads (local, remote, proxy); clients mirror it as `DEFAULT_EFFORT`. -/
def defaultModelEffort : String := "medium"

/-- The effort to launch `backend` with: the explicit one, else `defaultModelEffort` on the
    harnesses that take an effort argument. Antigravity bakes effort into the Carbon/Argon/Neon
    model id (`normalizeAntigravityCliModel`); every other harness keeps its own default. -/
def resolveModelEffort (backend : String) (effort? : Option String) : Option String :=
  match effort?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
  | some e => some e
  | none =>
    if backend == "claudecode" || backend == "codex" || backend == "pi" then some defaultModelEffort
    else none

/-- Build CLI arguments for a warm bidirectional Claude Code process. -/
def buildWarmClaudeArgs
    (mode : ClaudePermissionMode)
    (model? : Option String := none)
    (effort? : Option String := none)
    (sessionId : String := "")
    (resumeExisting : Bool := false) : Array String := Id.run do
  let mut args : Array String := #[
    "--print",
    "--input-format", "stream-json",
    "--output-format", "stream-json",
    "--permission-prompt-tool", "stdio",
    "--verbose",
    "--include-partial-messages",
    "--disallowedTools", "CronCreate,CronDelete,CronList"
  ]
  match mode with
  | .bypassPermissions =>
    args := args.push "--dangerously-skip-permissions"
  | .plan =>
    args := args ++ #["--allow-dangerously-skip-permissions", "--permission-mode", "plan"]
  | other =>
    args := args ++ #["--allow-dangerously-skip-permissions", "--permission-mode", other.toCliWire]
  if let some rawModel := model?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) then
    let bare := if rawModel.startsWith "anthropic/" then (rawModel.drop 10).toString else rawModel
    args := args ++ #["--model", bare]
  if let some eff := effort?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) then
    args := args ++ #["--effort", eff]
  let cleanSid := sessionId.trimAscii.toString
  if !cleanSid.isEmpty then
    if resumeExisting then
      args := args ++ #["--resume", cleanSid]
    else
      args := args ++ #["--session-id", cleanSid]
  return args

/-- Encode the initial `initialize` control handshake frame written to Claude's stdin. -/
def encodeInitializeRequest (reqId : String := "orb-init") : String :=
  renderCompact (.obj #[
    ("type", .str "control_request"),
    ("request_id", .str reqId),
    ("request", .obj #[("subtype", .str "initialize")])
  ])

/-- Encode a mid-session `set_permission_mode` control request frame for Claude's stdin. -/
def encodeSetPermissionModeRequest (reqId : String) (mode : ClaudePermissionMode) : String :=
  renderCompact (.obj #[
    ("type", .str "control_request"),
    ("request_id", .str reqId),
    ("request", .obj #[
      ("subtype", .str "set_permission_mode"),
      ("mode", .str mode.toCliWire)
    ])
  ])

/-- Encode a mid-session `set_model` control request frame for Claude's stdin. -/
def encodeSetModelRequest (reqId : String) (model : String) : String :=
  let bare := if model.startsWith "anthropic/" then (model.drop 10).toString else model
  renderCompact (.obj #[
    ("type", .str "control_request"),
    ("request_id", .str reqId),
    ("request", .obj #[
      ("subtype", .str "set_model"),
      ("model", .str bare)
    ])
  ])

/-- Guess MIME media type from file path extension for base64 image blocks. -/
private def guessImageMediaType (path : String) : String :=
  let low := path.toLower
  if low.endsWith ".png" then "image/png"
  else if low.endsWith ".webp" then "image/webp"
  else if low.endsWith ".gif" then "image/gif"
  else "image/jpeg"

/-- Encode a user message frame (`{"type":"user","message":{"role":"user","content":...}}`) for warm Claude stdin. -/
def encodeClaudeUserTurn (prompt : String) (imageBlocks : Array (String × String) := #[]) : String :=
  if imageBlocks.isEmpty then
    renderCompact (.obj #[
      ("type", .str "user"),
      ("message", .obj #[
        ("role", .str "user"),
        ("content", .str prompt)
      ])
    ])
  else
    let imgJvs : Array JVal := imageBlocks.map fun (mediaType, b64) =>
      .obj #[
        ("type", .str "image"),
        ("source", .obj #[
          ("type", .str "base64"),
          ("media_type", .str mediaType),
          ("data", .str b64)
        ])
      ]
    let blocks := imgJvs.push (.obj #[("type", .str "text"), ("text", .str prompt)])
    renderCompact (.obj #[
      ("type", .str "user"),
      ("message", .obj #[
        ("role", .str "user"),
        ("content", .arr blocks)
      ])
    ])

/-- Structured interactive request surfaced from Claude `control_request` (`can_use_tool`) to Desktop/iOS/Android. -/
structure PendingControlRequest where
  requestId    : String
  method       : String   -- "claude_questions" | "plan" | "permission"
  toolName     : String
  originalInput : JVal
  suggestions  : JVal := .arr #[]
  uiParams     : JVal
  deriving Repr, BEq, Inhabited

/-- Parse a Claude stdout JSON object into `some PendingControlRequest` if it is a `control_request` (`can_use_tool`). -/
def parseClaudeControlRequest? (ev : JVal) : Option PendingControlRequest := do
  guard ((ev.fieldStr? "type") == some "control_request")
  let reqId ← ev.fieldStr? "request_id"
  guard (!reqId.isEmpty)
  let reqObj := ev.fieldOrNull "request"
  guard ((reqObj.fieldStr? "subtype") == some "can_use_tool")
  let toolName := (reqObj.fieldStr? "tool_name").getD "Tool"
  let input := match reqObj.field? "input" with
    | some v => v
    | none => .obj #[]
  let suggestions := match reqObj.field? "permission_suggestions" with
    | some (.arr xs) => JVal.arr xs
    | _ => JVal.arr #[]
  if toolName == "AskUserQuestion" then
    return {
      requestId := reqId
      method := "claude_questions"
      toolName := toolName
      originalInput := input
      suggestions := suggestions
      uiParams := input
    }
  else if toolName == "ExitPlanMode" then
    return {
      requestId := reqId
      method := "plan"
      toolName := toolName
      originalInput := input
      suggestions := suggestions
      uiParams := input
    }
  else
    let uiParams := JVal.obj #[
      ("tool", .str toolName),
      ("input", input),
      ("suggestions", suggestions)
    ]
    return {
      requestId := reqId
      method := "permission"
      toolName := toolName
      originalInput := input
      suggestions := suggestions
      uiParams := uiParams
    }

/-- Insert or replace field `k` in a JSON object `jv`. -/
private def upsertJsonField (jv : JVal) (k : String) (v : JVal) : JVal :=
  match jv with
  | .obj fields =>
    let filtered := fields.filter (fun (fk, _) => fk != k)
    .obj (filtered.push (k, v))
  | _ => .obj #[(k, v)]

/-- Translate a UI interaction answer (`{answers}`, `{action: "accept"|"accept_session"|"revise", feedback?}`)
    into the exact Claude `control_response` NDJSON line, plus whether plan implementation mode was approved. -/
def buildClaudeControlResponse (pending : PendingControlRequest) (answer : JVal) : String × Bool :=
  let act := (answer.fieldStr? "action").getD "revise"
  let approvedPlan := pending.method == "plan" && (act == "accept" || act == "accept_session")
  let innerResp : JVal :=
    if pending.method == "claude_questions" then
      let answersVal := match answer.field? "answers" with
        | some (.arr rows) =>
          -- Convert MCP `string[][]` positional answers onto Claude's `{question: answer}` object
          Id.run do
            let questions := (pending.originalInput.fieldArr? "questions").getD #[]
            let mut pairs : Array (String × JVal) := #[]
            for i in [:rows.size] do
              let qText :=
                match questions[i]? with
                | some qObj => (qObj.fieldStr? "question").orElse (fun _ => qObj.fieldStr? "header") |>.getD s!"q{i}"
                | none => s!"q{i}"
              let joined :=
                match rows[i]! with
                | .arr opts => String.intercalate ", " (opts.filterMap JVal.asStr? |>.toList)
                | .str s => s
                | other => renderCompact other
              pairs := pairs.push (qText, .str joined)
            return .obj pairs
        | some a => a
        | none => .obj #[]
      let updated := upsertJsonField pending.originalInput "answers" answersVal
      .obj #[
        ("behavior", .str "allow"),
        ("updatedInput", updated)
      ]
    else if pending.method == "plan" then
      if approvedPlan then
        .obj #[
          ("behavior", .str "allow"),
          ("updatedInput", pending.originalInput)
        ]
      else
        let fb := ((answer.fieldStr? "feedback").filter (fun s => !s.trimAscii.toString.isEmpty)).getD "Please revise the plan."
        .obj #[
          ("behavior", .str "deny"),
          ("message", .str fb)
        ]
    else
      if act == "accept" then
        .obj #[
          ("behavior", .str "allow"),
          ("updatedInput", pending.originalInput)
        ]
      else if act == "accept_session" then
        let baseFields : Array (String × JVal) := #[
          ("behavior", .str "allow"),
          ("updatedInput", pending.originalInput)
        ]
        let withPerms := match pending.suggestions with
          | .arr xs =>
            if xs.isEmpty then
              -- Provide a session-scoped rule for this tool if Claude sent no explicit suggestions
              baseFields.push ("updatedPermissions", .arr #[
                .obj #[
                  ("type", .str "addRules"),
                  ("rules", .arr #[.obj #[("toolName", .str pending.toolName)]]),
                  ("behavior", .str "allow"),
                  ("destination", .str "session")
                ]
              ])
            else
              baseFields.push ("updatedPermissions", .arr xs)
          | _ => baseFields
        .obj withPerms
      else
        let fb := ((answer.fieldStr? "feedback").filter (fun s => !s.trimAscii.toString.isEmpty)).getD "The user declined this action."
        .obj #[
          ("behavior", .str "deny"),
          ("message", .str fb)
        ]
  let envelope := renderCompact (.obj #[
    ("type", .str "control_response"),
    ("response", .obj #[
      ("subtype", .str "success"),
      ("request_id", .str pending.requestId),
      ("response", innerResp)
    ])
  ])
  (envelope, approvedPlan)

/-- Live activity row mirroring `orb/src/localAgents.ts` (`LocalActivity`). -/
structure LocalActivityItem where
  id             : String
  label          : String
  done           : Bool := false
  failed         : Bool := false
  kind           : String := "command"
  background     : Bool := false
  toolUseId?     : Option String := none
  detail?        : Option String := none
  /-- Why a failed tool call failed (harness error text, bounded); `none` otherwise. -/
  error?         : Option String := none
  args?          : Option JVal := none
  result?        : Option String := none
  status         : String := "running"
  startedAt      : UInt64 := 0
  updatedAt      : UInt64 := 0
  finishedAt?    : Option UInt64 := none
  thinkingTokens? : Option UInt64 := none
  deriving Repr, BEq, Inhabited

def LocalActivityItem.toJVal (a : LocalActivityItem) : JVal := Id.run do
  let mut fields : Array (String × JVal) := #[
    ("id", .str a.id),
    ("tool_call_id", .str (a.toolUseId?.getD a.id)),
    ("name", .str a.label),
    ("tool_name", .str a.label),
    ("label", .str a.label),
    ("done", .bool a.done),
    ("failed", .bool a.failed),
    ("kind", .str a.kind),
    ("background", .bool a.background),
    ("status", .str a.status),
    ("started_at", .nat a.startedAt.toNat),
    ("updated_at", .nat a.updatedAt.toNat)
  ]
  if let some tid := a.toolUseId? then fields := fields.push ("tool_use_id", .str tid)
  if let some det := a.detail? then fields := fields.push ("detail", .str det)
  if let some err := a.error? then fields := fields.push ("error", .str err)
  if let some args := a.args? then fields := fields.push ("args", args)
  if let some res := a.result? then fields := fields.push ("result", .str res)
  if let some fin := a.finishedAt? then fields := fields.push ("finished_at", .nat fin.toNat)
  if let some tok := a.thinkingTokens? then fields := fields.push ("thinking_tokens", .nat tok.toNat)
  return .obj fields

/-- Snapshot of a local or Core-managed CLI run matching `PollLocal` in `orb/src/localAgents.ts`. -/
structure LocalRunState where
  runId            : String
  generation       : UInt64
  harness          : String
  cwd              : String
  worktreePath?    : Option String := none
  permissionMode   : ClaudePermissionMode := .bypassPermissions
  text             : String := ""
  done             : Bool := false
  resumed          : Bool := false
  stopping         : Bool := false
  exitCode?        : Option Int := none
  sessionId?       : Option String := none
  error?           : Option String := none
  retryable        : Bool := false
  activities       : Array LocalActivityItem := #[]
  turnCount        : Nat := 0
  model?           : Option String := none
  inputTokens?     : Option UInt64 := none
  outputTokens?    : Option UInt64 := none
  cacheReadTokens? : Option UInt64 := none
  costCents        : UInt64 := 0
  lastProgressEpoch : UInt64 := 0
  receiptRunId?    : Option String := none
  deriving Repr, BEq, Inhabited

/-- A plan refusal can select another login only before any visible work.
    Tool activity alone is enough to rule out replay, even with no final text. -/
def LocalRunState.blocksPlanReplay (s : LocalRunState) : Bool :=
  s.stopping || !s.text.isEmpty || !s.activities.isEmpty

/-- A tool call has started and not finished. Harnesses print nothing while one runs. -/
def LocalRunState.toolInFlight (s : LocalRunState) : Bool :=
  s.activities.any fun a => !a.done && !a.background

def LocalRunState.toPollJVal (s : LocalRunState) : JVal := Id.run do
  let mut fields : Array (String × JVal) := #[
    ("text", .str s.text),
    ("done", .bool s.done),
    ("resumed", .bool s.resumed),
    ("activities", .arr (s.activities.map LocalActivityItem.toJVal))
  ]
  if s.stopping then fields := fields.push ("stopping", .bool true)
  if s.retryable then fields := fields.push ("retryable", .bool true)
  match s.exitCode? with
  | some c => fields := fields.push ("exit_code", .int c)
  | none   => fields := fields.push ("exit_code", .null)
  match s.sessionId? with
  | some sid => fields := fields.push ("session_id", .str sid)
  | none     => fields := fields.push ("session_id", .null)
  match s.error? with
  | some err => fields := fields.push ("error", .str err)
  | none     => fields := fields.push ("error", .null)
  if let some wt := s.worktreePath? then
    fields := fields.push ("worktree_path", .str wt)
  fields := fields.push ("permission_mode", .str s.permissionMode.toUiWire)
  return .obj fields

/-- Format human-readable model label from a Claude model ID (`claude-sonnet-5-5` -> `Claude Sonnet 5.5`). -/
def formatClaudeModelDisplayName (id : String) : String := Id.run do
  let body := if id.startsWith "claude-" then (id.drop 7).toString else id
  let mut words : Array String := #[]
  let mut vers : Array String := #[]
  for part in body.splitOn "-" do
    if part.length >= 8 && part.toList.all Char.isDigit then
      break
    else if !part.isEmpty && part.toList.all Char.isDigit then
      vers := vers.push part
    else if !part.isEmpty then
      let cs := part.toList
      let cap := String.ofList (cs.head!.toUpper :: cs.tail!)
      words := words.push cap
  let base := if words.isEmpty then "Claude" else "Claude " ++ String.intercalate " " words.toList
  return if vers.isEmpty then base else base ++ " " ++ String.intercalate "." vers.toList

private def isValidClaudeModelId (s : String) : Bool :=
  s.startsWith "claude-" && s.length > 7 && s.length <= 100 &&
  s.toList.all (fun c => c.isLower || c.isDigit || c == '-')

private def claudeClassAndVersion (modelId : String) : String × Array Nat := Id.run do
  let body := if modelId.startsWith "claude-" then (modelId.drop 7).toString else modelId
  let mut words : Array String := #[]
  let mut vers : Array Nat := #[]
  for part in body.splitOn "-" do
    if part.length >= 8 && part.toList.all Char.isDigit then
      break
    else if let some n := part.toNat? then
      vers := vers.push n
    else if !part.isEmpty then
      words := words.push part
  return (String.intercalate "-" words.toList, vers)

private def versionArrGt (a b : Array Nat) : Bool := Id.run do
  let n := Nat.max a.size b.size
  for i in [0:n] do
    let va := (a[i]?).getD 0
    let vb := (b[i]?).getD 0
    if va != vb then return va > vb
  return false

private def claudeClassRank (cls : String) : Nat :=
  match cls with
  | "opus"   => 0
  | "fable"  => 1
  | "mythos" => 2
  | "sonnet" => 3
  | "haiku"  => 4
  | _        => 5

/-- Extract `(modelId, displayLabel)` pairs from Claude's `control_response` to `initialize`.
    Deduplicates to the newest release per Claude model class (including exact `claude-*` entries
    without a short alias such as `claude-mythos-5-2`) and always orders Opus first so Fable is
    never selected by default. -/
def parseClaudeInitializeModels? (jv : JVal) (expectedReqId : String := "orb-model-discovery") : Option (Array (String × String)) := do
  guard ((jv.fieldStr? "type") == some "control_response")
  let resp := jv.fieldOrNull "response"
  guard ((resp.fieldStr? "request_id") == some expectedReqId)
  let inner := match resp.field? "response" with
    | some r => r
    | none => resp
  let modelsArr ← inner.fieldArr? "models"
  let mut byClass : Array (String × Array Nat × String) := #[]
  for entry in modelsArr do
    let rawVal := (entry.fieldStr? "value").getD ""
    if !rawVal.isEmpty && rawVal != "default" then
      let cand? : Option String :=
        match entry.fieldStr? "resolvedModel" with
        | some resolved => if isValidClaudeModelId resolved then some resolved else if isValidClaudeModelId rawVal then some rawVal else none
        | none => if isValidClaudeModelId rawVal then some rawVal else none
      if let some modelId := cand? then
        let (cls, ver) := claudeClassAndVersion modelId
        if !cls.isEmpty then
          match byClass.findIdx? (fun (c, _, _) => c == cls) with
          | none => byClass := byClass.push (cls, ver, modelId)
          | some idx =>
            let (_, prevVer, _) := byClass[idx]!
            if versionArrGt ver prevVer then
              byClass := byClass.set! idx (cls, ver, modelId)
  let sorted := byClass.qsort fun (c1, _, m1) (c2, _, m2) =>
    let r1 := claudeClassRank c1
    let r2 := claudeClassRank c2
    if r1 != r2 then r1 < r2 else m1 < m2
  return sorted.map fun (_, _, modelId) => (modelId, formatClaudeModelDisplayName modelId)

private def antigravityTierVariant? (m : String) : Option (String × String) :=
  let validTier (s : String) : Bool := s == "low" || s == "medium" || s == "high"
  #[
    ("gemini-4-carbon-", "gemini-4-carbon"),
    ("agy-model-", "gemini-4-carbon"),
    ("gemini-4-argon-", "gemini-4-argon"),
    ("agy-demo-", "gemini-4-argon"),
    ("gemini-4-neon-", "gemini-4-neon")
  ].findSome? fun (pfx, base) =>
    if m.startsWith pfx then
      let lvl := (m.drop pfx.length).toString
      if validTier lvl then some (base, lvl) else none
    else none

/-- Group Antigravity Carbon (`gemini-4-carbon-{low,medium,high}` / legacy `agy-model-{low,medium,high}`),
    Argon (`gemini-4-argon-{low,medium,high}` / legacy `agy-demo-{low,medium,high}`),
    and Neon (`gemini-4-neon-{low,medium,high}`) variants into base `(id, label)` pairs. -/
def groupAntigravityModels (raw : Array (String × String)) : Array (String × String) := Id.run do
  let mut seen : Array String := #[]
  let mut out : Array (String × String) := #[]
  for (rawId, rawLabel) in raw do
    let (id, label) := match antigravityTierVariant? rawId with
      | some (base, lvl) =>
        let suf := if lvl == "low" then " (Low)" else if lvl == "medium" then " (Medium)" else " (High)"
        let stripped := if rawLabel.endsWith suf then (rawLabel.dropEnd suf.length).toString else rawLabel
        (base, stripped)
      | none => (rawId, rawLabel)
    if !seen.contains id then
      seen := seen.push id
      out := out.push (id, label)
  return out

/-- Resolve an executable binary path from an optional override, `PATH`, and standard macOS/Linux user bin locations. -/
def resolveHarnessBinary? (binName : String) (overridePath? : Option String := none) : IO (Option String) := do
  if let some rawOv := overridePath? then
    let ov := rawOv.trimAscii.toString
    if !ov.isEmpty then
      if (← System.FilePath.pathExists (System.FilePath.mk ov)) then
        return some ov
      else
        return none
  let home := ((← IO.getEnv "HOME").getD "").trimAscii.toString
  let user := ((← IO.getEnv "USER").getD "").trimAscii.toString
  let pathEnv := ((← IO.getEnv "PATH").getD "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin").trimAscii.toString
  let mut dirs : Array String := (pathEnv.splitOn ":").filter (!·.isEmpty) |>.toArray
  if !home.isEmpty then
    for extra in #[s!"{home}/.local/bin", s!"{home}/.opencode/bin", s!"{home}/.claude/local", s!"{home}/.bun/bin", s!"{home}/.npm-global/bin", s!"{home}/.cargo/bin", s!"{home}/.nix-profile/bin", s!"{home}/.local/state/nix/profile/bin", s!"{home}/bin"] do
      if !dirs.contains extra then dirs := dirs.push extra
  if !user.isEmpty then
    let nixUserDir := s!"/etc/profiles/per-user/{user}/bin"
    if !dirs.contains nixUserDir then dirs := dirs.push nixUserDir
  for extraSys in #["/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] do
    if !dirs.contains extraSys then dirs := dirs.push extraSys
  for d in dirs do
    let cand := if d.endsWith "/" then s!"{d}{binName}" else s!"{d}/{binName}"
    if (← System.FilePath.pathExists cand) then
      let stMeta ← lstatInfo cand
      -- bit 0 = exists, ensure not directory (S_IFDIR check via pathExists + file check)
      if stMeta != 0 && !(← System.FilePath.isDir cand) then
        return some cand
  return none

/-- Probe `--version` quickly (bounded output) for an installed binary. -/
private def probeBinaryVersion? (binPath : String) : IO (Option String) := do
  match ← (IO.Process.output {
    cmd := binPath
    args := #["--version"]
    env := #[("CI", some "1"), ("NO_COLOR", some "1")]
  }).toBaseIO with
  | .error _ => return none
  | .ok out =>
    let raw := if !out.stdout.trimAscii.toString.isEmpty then out.stdout else out.stderr
    let firstLine := ((raw.splitOn "\n").headD "").trimAscii.toString
    return if firstLine.isEmpty then none else some ((firstLine.take 80).toString)

/-- Drain complete `\n`-delimited lines from a `ByteArray` accumulator without panicking when multi-byte UTF-8 sequences split across pipe reads. -/
private def drainNewlineByteLines (acc : ByteArray) : Array String × ByteArray := Id.run do
  let mut lines : Array String := #[]
  let mut start : Nat := 0
  for i in [0:acc.size] do
    if acc[i]! == 0x0A then
      let slice := acc.extract start i
      let decoded := (String.fromUTF8? slice).getD ""
      lines := lines.push decoded
      start := i + 1
  let rem := if start == 0 then acc else acc.extract start acc.size
  return (lines, rem)

/-- Discover Claude Code's available models via the zero-inference `initialize` control handshake. -/
def probeClaudeModels (binPath : String) : IO (Except String (Array (String × String))) := do
  if binPath.trimAscii.toString.isEmpty || !(← System.FilePath.pathExists binPath) then
    return .error "Claude Code is unavailable"
  let envPairs ← currentEnvPairs
  let mut envStrs : Array String := #[]
  for (k, v) in envPairs do
    if k != "CLAUDECODE" then
      envStrs := envStrs.push s!"{k}={v}"
  let args := #["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
  let spawned ← match ← (spawnPgrp binPath args envStrs (pipeStdin := true) (nullStdio := true) (pipeStdout := true)).toBaseIO with
    | .error _ => return .error "Claude Code is unavailable"
    | .ok sp => pure sp
  let initLine := encodeInitializeRequest "orb-model-discovery" ++ "\n"
  let _ ← writeFdAll spawned.stdinFd initLine.toUTF8
  closeFdRaw spawned.stdinFd
  -- Read stdout lines for up to ~8 seconds
  let foundRef ← IO.mkRef (none : Option (Array (String × String)))
  let readerTask ← IO.asTask do
    let mut buf := ByteArray.empty
    let mut totalBytes : Nat := 0
    let mut keepReading := true
    while keepReading && totalBytes < 2 * 1024 * 1024 do
      match ← (readFdChunk spawned.stdoutFd 8192).toBaseIO with
      | .error _ => keepReading := false
      | .ok chunk =>
        if chunk.isEmpty then
          keepReading := false
        else
          totalBytes := totalBytes + chunk.size
          let (lines, rem) := drainNewlineByteLines (buf ++ chunk)
          buf := rem
          for ln in lines do
            let clean := ln.trimAscii.toString
            if !clean.isEmpty then
              if let .ok jv := OrbBin.Json.parse clean then
                if let some models := parseClaudeInitializeModels? jv "orb-model-discovery" then
                  foundRef.set (some models)
                  keepReading := false
  let mut waitedMs : Nat := 0
  while waitedMs < 8000 && (← foundRef.get).isNone && ! (← IO.hasFinished readerTask) do
    IO.sleep 50
    waitedMs := waitedMs + 50
  let _ ← killSig (-spawned.pid) 9
  closeFdRaw spawned.stdoutFd
  let _ ← waitpidBlock spawned.pid
  match ← foundRef.get with
  | some models =>
    if models.isEmpty then return .error "Claude Code listed no models"
    else return .ok models
  | none =>
    if waitedMs >= 8000 then return .error "Claude Code model discovery timed out"
    else return .error "Sign in with claude on this computer"

def parseAntigravityModelList (output : String) : Except String (Array (String × String)) := do
  let mut pairs : Array (String × String) := #[]
  for line in output.splitOn "\n" do
    let clean := (line.dropEndWhile (· == '\r')).toString
    let cols := clean.splitOn "\t"
    if h : cols.length >= 2 then
      let id := cols[0].trimAscii.toString
      let label := (String.intercalate "\t" cols.tail!).trimAscii.toString
      if !id.isEmpty && !label.isEmpty then
        pairs := pairs.push (id, label)
  let grouped := groupAntigravityModels pairs
  if grouped.isEmpty then
    throw "No Antigravity models are available for this account"
  return grouped


/-- Discover Antigravity (`agy`) models via `agy models`. -/
def probeAntigravityModels (binPath : String) : IO (Except String (Array (String × String))) := do
  if binPath.trimAscii.toString.isEmpty || !(← System.FilePath.pathExists binPath) then
    return .error "Antigravity CLI is not installed"
  match ← (IO.Process.output {
    cmd := binPath
    args := #["models"]
    env := #[("NO_COLOR", some "1")]
  }).toBaseIO with
  | .error _ => return .error "Antigravity model discovery failed"
  | .ok out =>
    if out.exitCode != 0 then
      return .error "Sign in with agy on this computer"
    return parseAntigravityModelList out.stdout

/-- Capitalize well-known provider/vendor slugs for human-readable OpenCode model labels. -/
private def formatOpenCodeVendorName (slug : String) : String :=
  match slug.trimAscii.toString.toLower with
  | "orbrouter" => "Orb Router"
  | "opencode" => "OpenCode"
  | "anthropic" => "Anthropic"
  | "openai" => "OpenAI"
  | "antigravity" => "Antigravity"
  | "google" | "gemini" => "Google"
  | "xai" | "grok" => "xAI"
  | "mistral" => "Mistral"
  | "deepseek" => "DeepSeek"
  | "openrouter" => "OpenRouter"
  | other =>
    match other.toList with
    | [] => "OpenCode"
    | c :: cs => String.ofList (c.toUpper :: cs)

/-- Format an OpenCode `<provider>/<model>` ID into Orb's `<Group> — <Model>` picker convention. -/
def formatOpenCodeModelLabel (modelId : String) (providerNames : Array (String × String) := #[]) : String := Id.run do
  let lookupProv (p : String) : String :=
    match providerNames.find? (fun (k, _) => k == p) with
    | some (_, n) => if n.trimAscii.toString.isEmpty then formatOpenCodeVendorName p else n.trimAscii.toString
    | none => formatOpenCodeVendorName p
  let capWord (w : String) : String :=
    match w.toList with
    | [] => w
    | c :: cs => String.ofList (c.toUpper :: cs)
  let segs := (modelId.trimAscii.toString.splitOn "/").filter (!·.isEmpty)
  match segs with
  | ["builtin", chain] =>
    return s!"Routing — {capWord chain}"
  | [_prov, "builtin", chain] =>
    return s!"Routing — {capWord chain}"
  | [prov, modelName] =>
    return s!"{lookupProv prov} — {modelName}"
  | prov :: subprov :: rest =>
    if rest.isEmpty then
      return s!"{lookupProv prov} — {subprov}"
    else
      let tail := String.intercalate "/" rest
      return s!"{lookupProv prov} ({formatOpenCodeVendorName subprov}) — {tail}"
  | _ => return modelId.trimAscii.toString

/-- Strip `//` line comments outside JSON string literals for `opencode.jsonc` configs. -/
private def stripJsoncLineComments (s : String) : String := Id.run do
  let mut out := ""
  let mut inStr := false
  let mut esc := false
  let chars := s.toList.toArray
  let mut i : Nat := 0
  while i < chars.size do
    let c := chars[i]!
    if inStr then
      out := out.push c
      if esc then esc := false
      else if c == '\\' then esc := true
      else if c == '"' then inStr := false
      i := i + 1
    else if c == '"' then
      inStr := true
      out := out.push c
      i := i + 1
    else if c == '/' && i + 1 < chars.size && chars[i + 1]! == '/' then
      i := i + 2
      while i < chars.size && chars[i]! != '\n' do
        i := i + 1
    else
      out := out.push c
      i := i + 1
  return out

/-- Read non-secret model & provider metadata from `~/.config/opencode/opencode.json` (or `opencode.jsonc`). -/
def readLocalOpenCodeConfigInfo (homeOverride? : Option String := none) : IO (Option String × Array (String × String) × Array String) := do
  let xdg := ((← IO.getEnv "XDG_CONFIG_HOME").getD "").trimAscii.toString
  let home ← match homeOverride?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
    | some h => pure h
    | none => pure (((← IO.getEnv "HOME").getD "").trimAscii.toString)
  let cfgDir :=
    if homeOverride?.isNone && !xdg.isEmpty then System.FilePath.mk xdg / "opencode"
    else if !home.isEmpty then System.FilePath.mk home / ".config" / "opencode"
    else System.FilePath.mk "/nonexistent"
  let jsonPath := cfgDir / "opencode.json"
  let jsoncPath := cfgDir / "opencode.jsonc"
  let (cfgPath, isJsonc) ←
    if ← jsonPath.pathExists then pure (jsonPath, false)
    else if ← jsoncPath.pathExists then pure (jsoncPath, true)
    else return (none, #[], #[])
  let raw0 ← try IO.FS.readFile cfgPath catch _ => pure ""
  let raw := if isJsonc then stripJsoncLineComments raw0 else raw0
  if raw.trimAscii.toString.isEmpty then
    return (none, #[], #[])
  let .ok jv := OrbBin.Json.parse raw
    | return (none, #[], #[])
  let defModel? := (jv.fieldStr? "model").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let provObj := match jv.field? "providers" with
    | some p => p
    | none => jv.fieldOrNull "provider"
  let mut provNames : Array (String × String) := #[]
  let mut cfgModels : Array String := #[]
  if let .obj kvs := provObj then
    for (pk, pv) in kvs do
      let disp := (pv.fieldStr? "name").getD ""
      provNames := provNames.push (pk, disp)
      if let .obj mkvs := pv.fieldOrNull "models" then
        for (mk, _) in mkvs do
          let fullId := s!"{pk}/{mk}"
          if !cfgModels.contains fullId then
            cfgModels := cfgModels.push fullId
  return (defModel?, provNames, cfgModels)

/-- Resolve a requested OpenCode model ID against the local OpenCode configuration so Core/saved/btw
    unprefixed IDs (e.g. `builtin/fast`, `builtin/smart`, `sandboxed-sh/builtin/smart`) map cleanly to
    the user's configured local provider (e.g. `orbrouter/builtin/fast`). -/
def resolveOpenCodeModelForLocal
    (requestedModel? : Option String)
    (defaultModel? : Option String)
    (knownProviders : Array String)
    (knownModels : Array String) : Option String := Id.run do
  let some raw := requestedModel?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    | return defaultModel?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let unprefixed :=
    if raw.startsWith "sandboxed-sh/" then (raw.drop 13).toString else raw
  -- Routing chains (`builtin/*`) are served by the Orb router provider, never by OpenCode's own
  -- `opencode` provider: drop that prefix so the chain is resolved like a bare ID.
  let clean :=
    if unprefixed.startsWith "opencode/builtin/" && !knownModels.contains unprefixed then (unprefixed.drop 9).toString
    else unprefixed
  if knownModels.contains clean then
    return some clean
  if clean.startsWith "builtin/" then
    -- Prefer the provider that actually lists this chain over a guessed default provider.
    let chainSuffix := s!"/{clean}"
    if let some matched := knownModels.find? (fun km => km.endsWith chainSuffix) then
      return some matched
  let firstSeg := (clean.splitOn "/").headD ""
  if firstSeg == "opencode" || knownProviders.contains firstSeg then
    return some clean
  let defProv? : Option String :=
    match defaultModel? with
    | some dm =>
      let segs := dm.trimAscii.toString.splitOn "/"
      if segs.length >= 2 && !segs[0]!.isEmpty then some segs[0]! else none
    | none => (knownProviders.find? (· != "opencode")).orElse (fun _ => knownProviders[0]?)
  if let some dp := defProv? then
    let cand := s!"{dp}/{clean}"
    if knownModels.contains cand || clean.startsWith "builtin/" then
      return some cand
  let suffix := s!"/{clean}"
  if let some matched := knownModels.find? (fun km => km.endsWith suffix) then
    return some matched
  return some clean

/-- Order discovered OpenCode model IDs with the user's configured default model and routing chains first. -/
def orderOpenCodeModelIds (ids : Array String) (defaultModel? : Option String) : Array String := Id.run do
  let mut unique : Array String := #[]
  for raw in ids do
    let m := raw.trimAscii.toString
    if !m.isEmpty && m.contains '/' && !m.contains ' ' && !unique.contains m then
      unique := unique.push m
  let defClean? := defaultModel?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let defProv? : Option String :=
    match defClean? with
    | some dm =>
      let segs := dm.splitOn "/"
      if segs.length >= 2 && !segs[0]!.isEmpty then some (segs[0]! ++ "/") else none
    | none => none
  let mut out : Array String := Array.mkEmpty unique.size
  let pushIfPresent (cand : String) (arr : Array String) : Array String :=
    if unique.contains cand && !arr.contains cand then arr.push cand else arr
  if let some dm := defClean? then
    out := pushIfPresent dm out
  for suffix in #["/builtin/smart", "/builtin/fast", "/builtin/cheap", "/builtin/assistant"] do
    for m in unique do
      if (m.endsWith suffix || m == (suffix.drop 1).toString) && !out.contains m then
        out := out.push m
  for m in unique do
    if ((m.splitOn "/builtin/").length > 1 || m.startsWith "builtin/") && !out.contains m then
      out := out.push m
  if let some pfx := defProv? then
    for m in unique do
      if m.startsWith pfx && !out.contains m then
        out := out.push m
  for m in unique do
    if !out.contains m then
      out := out.push m
  return out

/-- Discover OpenCode (`opencode`) models via `~/.config/opencode/opencode.json` (instant when configured)
    with fallback to `opencode models` CLI discovery. -/
def probeOpenCodeModels (binPath : String) (homeOverride? : Option String := none) : IO (Except String (Array (String × String))) := do
  if binPath.trimAscii.toString.isEmpty || !(← System.FilePath.pathExists binPath) then
    return .error "OpenCode CLI is not installed"
  let (defModel?, provNames, cfgModels) ← readLocalOpenCodeConfigInfo homeOverride?
  if !cfgModels.isEmpty then
    let orderedCfg := orderOpenCodeModelIds cfgModels defModel?
    if !orderedCfg.isEmpty then
      return .ok (orderedCfg.map fun id => (id, formatOpenCodeModelLabel id provNames))
  let cliIds ← match ← (IO.Process.output {
    cmd := binPath
    args := #["models"]
    env := #[("CI", some "1"), ("NO_COLOR", some "1")]
  }).toBaseIO with
  | .error _ => pure #[]
  | .ok out =>
    if out.exitCode != 0 then
      pure #[]
    else
      let mut parsed : Array String := #[]
      for line in out.stdout.splitOn "\n" do
        let clean := (line.dropEndWhile (· == '\r')).trimAscii.toString
        if !clean.isEmpty && clean.contains '/' && !clean.contains ' ' && !clean.startsWith "\x1b" then
          parsed := parsed.push clean
      pure parsed
  let combined := if cliIds.isEmpty then cfgModels else cliIds ++ cfgModels
  let ordered := orderOpenCodeModelIds combined defModel?
  if ordered.isEmpty then
    return .error "No OpenCode models are configured on this computer"
  return .ok (ordered.map fun id => (id, formatOpenCodeModelLabel id provNames))

/-- Scan local agent CLIs (`claudecode`, `codex`, `pi`, `opencode`, `antigravity`, `grok`, `vibe`) matching `ScanRow[]` in `orb/src/localAgents.ts`. -/
def scanInstalledHarnesses (overrides : JVal := .obj #[]) (homeOverride? : Option String := none) : IO JVal := do
  let specs : Array (String × String × Bool) := #[
    ("claudecode",  "claude",   true),
    ("codex",       "codex",    true),
    ("pi",          "pi",       true),
    ("opencode",    "opencode", true),
    ("antigravity", "agy",      false),
    ("grok",        "grok",     false),
    ("vibe",        "vibe-acp", false)
  ]
  let mut rows : Array JVal := Array.mkEmpty specs.size
  for (id, defaultBin, planSupported) in specs do
    let ov? := overrides.fieldStr? id
    let path? ← resolveHarnessBinary? defaultBin ov?
    let (installed, ver?) ← match path? with
      | some p =>
        let v? ← probeBinaryVersion? p
        pure (true, v?)
      | none => pure (false, none)
    let mut modelsJv : Array JVal := #[]
    let mut authErr? : Option String := none
    if id == "antigravity" then
      if let some p := path? then
        match ← probeAntigravityModels p with
        | .ok ms => modelsJv := ms.map fun (mId, mLbl) => .arr #[.str mId, .str mLbl]
        | .error e => authErr? := some e
    else if id == "opencode" && installed then
      let (defModel?, provNames, cfgModels) ← readLocalOpenCodeConfigInfo homeOverride?
      if !cfgModels.isEmpty then
        let orderedCfg := orderOpenCodeModelIds cfgModels defModel?
        modelsJv := orderedCfg.map fun mId => .arr #[.str mId, .str (formatOpenCodeModelLabel mId provNames)]
    rows := rows.push (.obj #[
      ("id", .str id),
      ("bin", .str defaultBin),
      ("path", match path? with | some p => .str p | none => .null),
      ("version", match ver? with | some v => .str v | none => .null),
      ("installed", .bool installed),
      ("plan_supported", .bool planSupported),
      ("models", .arr modelsJv),
      ("auth_error", match authErr? with | some e => .str e | none => .null)
    ])
  return .arr rows

/-- Callbacks fired asynchronously as a live harness session emits text deltas, activities, interactive requests, or turn completion. -/
structure HarnessCallbacks where
  -- One-shot launchers may only abandon their grant before process creation.
  oneShotSpawned?    : Option (IO.Ref Bool) := none
  onOutputEvent      : JVal → IO Unit := fun _ => pure ()
  onControlRequest   : PendingControlRequest → IO Unit := fun _ => pure ()
  onStructuredEvent  : String → JVal → IO Unit := fun _ _ => pure () -- `(eventType, payload)` for Core `mission_events`
  onTurnFinished     : LocalRunState → IO Unit := fun _ => pure ()

/-- Only this owner may reap the group leader. The kernel reserves its numerical PID
    until reap, including when it has exited ahead of its descendants. -/
inductive HarnessGroupState where
  | running | stopping | reaped (status : UInt32)

/-- Read the Linux kernel boot UUID (`/proc/sys/kernel/random/boot_id`) when available. -/
private def readLinuxBootId? : IO (Option String) := do
  match ← (IO.FS.readFile (System.FilePath.mk "/proc/sys/kernel/random/boot_id")).toBaseIO with
  | .ok raw =>
    let s := raw.trimAscii.toString
    return if s.isEmpty then none else some s
  | .error _ => return none

/-- Parse Linux `/proc/<pid>/stat` after the last `')'` of `(comm)`:
    returns `(stateChar, starttimeTicks)` where field 19 after `") "` is 1-based field 22 (`starttime`). -/
def parseLinuxProcStat? (raw : String) : Option (Char × UInt64) := Id.run do
  let bytes := raw.toUTF8
  let mut closeIdx? : Option Nat := none
  for i in [0:bytes.size] do
    if bytes.get! i == 41 then -- ')'
      closeIdx? := some i
  let some ci := closeIdx? | return none
  let tailBytes := bytes.extract (ci + 1) bytes.size
  let some tailStr := String.fromUTF8? tailBytes | return none
  let fields := (tailStr.trimAscii.toString.splitOn " ").filter (!·.isEmpty)
  let some stStr := fields[0]? | return none
  let some stChar := stStr.toList.head? | return none
  let some ticksStr := fields[19]? | return none
  let some ticks := ticksStr.toNat? | return none
  return some (stChar, ticks.toUInt64)

/-- Sample `(starttime_ticks)` for `pid` from Linux `/proc/<pid>/stat` when alive (non-zombie). -/
private def readLinuxProcStartTicks? (pid : Int64) : IO (Option UInt64) := do
  if pid <= 0 then return none
  match ← (IO.FS.readFile (System.FilePath.mk s!"/proc/{pid}/stat")).toBaseIO with
  | .error _ => return none
  | .ok raw =>
    match parseLinuxProcStat? raw with
    | some (stChar, ticks) =>
      if stChar == 'Z' || stChar == 'X' then return none
      else return some ticks
    | none => return none

/-- Verify whether `(pid, startTicks?, bootId?)` still refers to the same live process.
    On Linux with a recorded `(startTicks, bootId)` anchor, verifies `boot_id` and `/proc/<pid>/stat`
    `starttime` so PID reuse after exit/reboot is never misclassified as alive.
    Falls back to `kill(pid, 0)` on non-Linux hosts without `/proc`. -/
def isAnchoredProcessAlive (pid : Int64) (startTicks? : Option UInt64) (bootId? : Option String) : IO Bool := do
  if pid <= 0 then return false
  if let (some expectedTicks, some expectedBoot) := (startTicks?, bootId?) then
    if let some curBoot ← readLinuxBootId? then
      if curBoot != expectedBoot then return false
      match ← readLinuxProcStartTicks? pid with
      | some curTicks => return curTicks == expectedTicks
      | none => return false
  return (← killSig pid 0) == 0

/-- Restrict persisted spool filenames to safe ASCII identifiers (`[A-Za-z0-9_-]`, `1..128`). -/
def sanitizeSpoolId? (id : String) : Option String :=
  let s := id.trimAscii.toString
  if s.isEmpty || s.length > 128 then none
  else if s.all (fun c => c.isAlphanum || c == '-' || c == '_') then some s
  else none

structure HarnessProcessGroup extends SpawnedPgrp where
  -- Captured by the registered child, never resolved through the mission's
  -- latest callbacks. Concurrent Stop waiters may repeat this idempotent action.
  afterReap : IO Unit := pure ()
  lock : Std.Mutex Unit
  state : IO.Ref HarnessGroupState
  isDirectChild : Bool := true
  startTicks? : Option UInt64 := none
  bootId? : Option String := none

private def ownGroup (sp : SpawnedPgrp) : IO HarnessProcessGroup := do
  return { toSpawnedPgrp := sp, lock := ← Std.Mutex.new (), state := ← IO.mkRef .running }

private def reattachedGroup (pid : Int64) (startTicks? : Option UInt64) (bootId? : Option String) : IO HarnessProcessGroup := do
  return {
    toSpawnedPgrp := { pid := pid, stdinFd := -1, stdoutFd := -1 }
    lock := ← Std.Mutex.new ()
    state := ← IO.mkRef .running
    isDirectChild := false
    startTicks? := startTicks?
    bootId? := bootId?
  }

private def HarnessProcessGroup.pollExit (g : HarnessProcessGroup) : IO (Option UInt32) :=
  g.lock.atomically do
    match ← g.state.get with
    | .stopping => return none
    | .reaped code => return some code
    | .running =>
      if !g.isDirectChild then return none
      let code ← waitpidWnohang g.pid
      if code == 0xFFFFFFFF then return none
      g.state.set (.reaped code)
      return some code

private def HarnessProcessGroup.waitExit (g : HarnessProcessGroup) : IO UInt32 := do
  repeat
    if let some code ← g.pollExit then return code
    IO.sleep 20
  return 1

private def HarnessProcessGroup.signalRunning (g : HarnessProcessGroup) (sig : Int32) : IO Unit :=
  g.lock.atomically do
    if let .running ← g.state.get then
      if g.isDirectChild then
        discard <| killSig (-g.pid) sig
      else if ← isAnchoredProcessAlive g.pid g.startTicks? g.bootId? then
        discard <| killSig (-g.pid) sig

private def HarnessProcessGroup.claimStop (g : HarnessProcessGroup) : IO Unit :=
  g.lock.atomically do
    if let .running ← g.state.get then g.state.set .stopping

private def HarnessProcessGroup.finishStop (g : HarnessProcessGroup) : IO Unit :=
  g.lock.atomically do
    if let .stopping ← g.state.get then
      if g.isDirectChild then
        discard <| killSig (-g.pid) 15
        IO.sleep 80
        discard <| killSig (-g.pid) 9
        g.state.set (.reaped (← waitpidBlock g.pid))
      else
        if ← isAnchoredProcessAlive g.pid g.startTicks? g.bootId? then
          discard <| killSig (-g.pid) 15
          IO.sleep 80
          if ← isAnchoredProcessAlive g.pid g.startTicks? g.bootId? then
            discard <| killSig (-g.pid) 9
        g.state.set (.reaped 143)

/-- Live warm Claude Code process entry held open across multiple conversational turns. -/
structure WarmClaudeEntry extends HarnessProcessGroup where
  missionId        : String
  binPath          : String
  cwd              : String
  writeMu          : Std.Mutex Unit
  aliveRef         : IO.Ref Bool
  pendingReqsRef   : IO.Ref (Array PendingControlRequest)
  implementPlanRef : IO.Ref Bool
  permissionModeRef : IO.Ref ClaudePermissionMode
  /-- Set once the stdout reader has finished, including its end-of-stream turn handling. -/
  readerExitedRef  : IO.Ref Bool
  /-- Started with proxy `extraEnv` (a Core router credential that expires). Never reused. -/
  proxied          : Bool := false

/-- Shared manager supervising warm Claude Code processes and active one-shot CLI runs (`codex`, `opencode`, `antigravity`, `grok`, `vibe`). -/
structure WarmHarnessManager where
  mu           : Std.Mutex Unit
  registration : Std.Mutex Unit
  reattachMu   : Std.Mutex Unit
  reattachedRef : IO.Ref Bool
  spoolDir?    : Option System.FilePath := none
  stopEpochs : IO.Ref (Std.HashMap String Nat)
  launchGenerations : IO.Ref (Std.HashMap String UInt64)
  runsRef      : IO.Ref (Array (String × IO.Ref LocalRunState))
  warmProcsRef : IO.Ref (Array (String × WarmClaudeEntry))
  activeGroupsRef : IO.Ref (Array (String × HarnessProcessGroup))
  /-- Children claimed by Stop but not yet reaped. Protected by `registration`. -/
  stoppingGroupsRef : IO.Ref (Array (String × HarnessProcessGroup))
  callbacksRef : IO.Ref (Array (String × HarnessCallbacks))

/-- Create a fresh `WarmHarnessManager`. When `spoolDir?` is provided, one-shot harnesses
    (`antigravity`, `codex`, `grok`, `vibe`, one-shot `opencode`) spool stdout to disk and
    persist a liveness-anchored manifest so runs survive `orb-locald` restarts. -/
def newWarmHarnessManager (spoolDir? : Option System.FilePath := none) : IO WarmHarnessManager := do
  return {
    mu := ← Std.Mutex.new ()
    registration := ← Std.Mutex.new ()
    reattachMu := ← Std.Mutex.new ()
    reattachedRef := ← IO.mkRef false
    spoolDir? := spoolDir?
    stopEpochs := ← IO.mkRef {}
    launchGenerations := ← IO.mkRef {}
    runsRef := ← IO.mkRef #[]
    warmProcsRef := ← IO.mkRef #[]
    activeGroupsRef := ← IO.mkRef #[]
    stoppingGroupsRef := ← IO.mkRef #[]
    callbacksRef := ← IO.mkRef #[]
  }

/-- Delete the persisted one-shot run manifest for `id`, if present. -/
def removePersistedRunManifest (mgr : WarmHarnessManager) (id : String) : IO Unit := do
  let some dir := mgr.spoolDir? | return ()
  let some safe := sanitizeSpoolId? id | return ()
  discard <| (IO.FS.removeFile (dir / s!"{safe}.json")).toBaseIO

/-- Look up the current `LocalRunState` for `id`, if any. -/
def getRunState? (mgr : WarmHarnessManager) (id : String) : IO (Option LocalRunState) := do
  let runs ← mgr.runsRef.get
  match runs.find? (fun (k, _) => k == id) with
  | some (_, r) => some <$> r.get
  | none => pure none

/-- Clear any cached `sessionId?` on a finished `LocalRunState` for `id` (e.g. when a local
    Antigravity conversation switches between `Core accounts` private home and `Local login`). -/
def clearFinishedRunSessionId (mgr : WarmHarnessManager) (id : String) : IO Unit := do
  let runs ← mgr.runsRef.get
  if let some (_, r) := runs.find? (fun (k, _) => k == id) then
    r.modify fun s => if s.done then { s with sessionId? := none } else s

/-- List working directories of all currently non-done runs except `excludeId`. -/
def activeRunCwdsExcept (mgr : WarmHarnessManager) (excludeId : String) : IO (Array String) := do
  let runs ← mgr.runsRef.get
  let mut out : Array String := #[]
  for (rid, ref) in runs do
    if rid != excludeId then
      let st ← ref.get
      if !st.done && !st.cwd.isEmpty then
        out := out.push st.cwd
  return out

private def getCallbacksFor (mgr : WarmHarnessManager) (id : String) : IO HarnessCallbacks := do
  let cbs ← mgr.callbacksRef.get
  return ((cbs.find? (fun (k, _) => k == id)).map Prod.snd).getD {}

private def setCallbacksFor (mgr : WarmHarnessManager) (id : String) (cb : HarnessCallbacks) : IO Unit := do
  mgr.mu.atomically do
    let prev ← mgr.callbacksRef.get
    let filtered := prev.filter (fun (k, _) => k != id)
    mgr.callbacksRef.set (filtered.push (id, cb))

private def upsertRunStateRef (mgr : WarmHarnessManager) (id : String) (init : LocalRunState) : IO (IO.Ref LocalRunState) := do
  mgr.mu.atomically do
    let runs ← mgr.runsRef.get
    match runs.find? (fun (k, _) => k == id) with
    | some (_, existingRef) =>
      existingRef.set init
      return existingRef
    | none =>
      let r ← IO.mkRef init
      mgr.runsRef.set (runs.push (id, r))
      return r

/-- Write a single NDJSON line atomically to a warm Claude stdin pipe. -/
private def writeWarmStdinLine (entry : WarmClaudeEntry) (jsonLine : String) : IO Bool := do
  entry.writeMu.atomically do
    if !(← entry.aliveRef.get) then
      return false
    let bytes := (jsonLine ++ "\n").toUTF8
    let rc ← writeFdAll entry.stdinFd bytes
    if rc != 0 then
      entry.aliveRef.set false
      return false
    return true

/-- Inspect pending interactive `control_request` items on `id` (`AskUserQuestion`, plan, permission). -/
def pendingControlRequestsFor (mgr : WarmHarnessManager) (id : String) : IO (Array PendingControlRequest) := do
  let warm? ← mgr.mu.atomically do
    let ws ← mgr.warmProcsRef.get
    pure ((ws.find? (fun (k, _) => k == id)).map Prod.snd)
  match warm? with
  | none => return #[]
  | some entry => entry.pendingReqsRef.get

/-- Record recent progress epoch on an active local run (`RUN-02` inactivity supervision). -/
def touchRunProgress (mgr : WarmHarnessManager) (id : String) (nowSec : UInt64) : IO Unit := do
  let runs ← mgr.runsRef.get
  if let some (_, r) := runs.find? (fun (k, _) => k == id) then
    r.modify fun s => { s with lastProgressEpoch := nowSec }

/-- Answer a pending interactive `control_request` (`AskUserQuestion`, `ExitPlanMode`, or tool `permission`) on `id`. -/
def respondToControlRequest
    (mgr : WarmHarnessManager)
    (id : String)
    (requestId : String)
    (answer : JVal) : IO Bool := do
  let warm? ← mgr.mu.atomically do
    let ws ← mgr.warmProcsRef.get
    pure ((ws.find? (fun (k, _) => k == id)).map Prod.snd)
  let some entry := warm?
    | return false
  let pending? ← entry.writeMu.atomically do
    let ps ← entry.pendingReqsRef.get
    let matched? := ps.find? (fun p => p.requestId == requestId)
    if let some m := matched? then
      -- Publish progress before the supervisor can see the question disappear.
      touchRunProgress mgr id (← nowEpoch)
      entry.pendingReqsRef.set (ps.filter (fun p => p.requestId != m.requestId))
    pure matched?
  let some pending := pending?
    | return false
  let (line, approvedPlan) := buildClaudeControlResponse pending answer
  if approvedPlan then
    entry.implementPlanRef.set true
    entry.permissionModeRef.set .bypassPermissions
  writeWarmStdinLine entry line

/-- Dynamically update Claude's permission mode mid-session over warm stdio. -/
def setSessionPermissionMode
    (mgr : WarmHarnessManager)
    (id : String)
    (mode : ClaudePermissionMode) : IO Bool := do
  let runs ← mgr.runsRef.get
  if let some (_, stRef) := runs.find? (fun (k, _) => k == id) then
    stRef.modify fun s => { s with permissionMode := mode }
  let ws ← mgr.warmProcsRef.get
  match ws.find? (fun (k, _) => k == id) with
  | none => return true
  | some (_, entry) =>
    entry.permissionModeRef.set mode
    let reqId ← newUuidV4
    writeWarmStdinLine entry (encodeSetPermissionModeRequest s!"orb-mode-{reqId}" mode)

-- A failing finalizer must not strand this group in the stopping set or
-- prevent the remaining groups from being reaped.
private def finalizeReapedGroup (g : HarnessProcessGroup) : IO Unit := do
  if let .error _ ← g.afterReap.toBaseIO then
    discard <| (IO.eprintln "[orb] harness cleanup failed after process exit").toBaseIO

/-- Stop any active run or warm Claude process for `id`, signalling the entire process group (`SIGTERM` then `SIGKILL`). -/
def stopHarnessRunThrough (mgr : WarmHarnessManager) (id : String)
    (through? : Option Nat) : IO Unit := do
  -- Core publishes launch generations under registration before committing
  -- the new run. A delayed stop may never claim a replacement's group.
  let replaced : IO Bool := do
    let some gen := through? | return false
    if ((← mgr.launchGenerations.get).getD id 0).toNat > gen then return true
    return (← getRunState? mgr id).any (fun st => st.generation.toNat > gen)
  let result ← mgr.registration.atomically <| mgr.mu.atomically do
    if ← replaced then return none
    mgr.stopEpochs.modify fun epochs => epochs.insert id (epochs.getD id 0 + 1)
    let ws ← mgr.warmProcsRef.get
    let w? := (ws.find? (fun (k, _) => k == id)).map Prod.snd
    if let some entry := w? then entry.aliveRef.set false
    mgr.warmProcsRef.set (ws.filter (fun (k, _) => k != id))
    let pids ← mgr.activeGroupsRef.get
    let p? := (pids.find? (fun (k, _) => k == id)).map Prod.snd
    mgr.activeGroupsRef.set (pids.filter (fun (k, _) => k != id))
    let runs ← mgr.runsRef.get
    let r? := (runs.find? (fun (k, _) => k == id)).map Prod.snd
    let claimed := (w?.map (·.toHarnessProcessGroup)).toList ++ p?.toList
    for g in claimed do g.claimStop
    let pending ← mgr.stoppingGroupsRef.get
    mgr.stoppingGroupsRef.set (pending ++ (claimed.map fun g => (id, g)).toArray)
    let output? ← match r? with
      | none => pure none
      | some stRef => do
        stRef.modify fun s =>
          if s.done then s else { s with stopping := true, done := true, exitCode? := some 143 }
        pure (some (← stRef.get, ← getCallbacksFor mgr id))
    return some (claimed ++ (pending.filterMap fun (k, g) => if k == id then some g else none).toList, output?)
  let some (groups, output?) := result | return ()
  -- The warm reader owns both pipe descriptors; Stop only signals and waits.
  for g in groups do
    g.finishStop
    -- The reader no longer owns this group and will skip finishTurn.
    -- Release only after waiting for the child, outside the manager locks.
    finalizeReapedGroup g
    mgr.registration.atomically do
      let pending ← mgr.stoppingGroupsRef.get
      mgr.stoppingGroupsRef.set (← pending.filterM fun (_, h) => return !(← g.state.ptrEq h.state))
  mgr.registration.atomically do
    unless ← replaced do removePersistedRunManifest mgr id
  if let some (finalSt, cb) := output? then
    cb.onOutputEvent (.obj #[
      ("text", .str finalSt.text),
      ("reset", .bool false),
      ("state", finalSt.toPollJVal)
    ])

/-- The stop receipt carries the generation after the interrupted turn.
    Convert before subtraction so a zero receipt cannot wrap to UInt64.max. -/
def stopHarnessBefore (mgr : WarmHarnessManager) (id : String) (stopGen : UInt64) : IO Unit :=
  stopHarnessRunThrough mgr id (some (stopGen.toNat - 1))

def stopHarnessRun (mgr : WarmHarnessManager) (id : String) : IO Unit :=
  stopHarnessRunThrough mgr id none

/-- Gracefully stop all active one-shot and warm local harness process groups during Core shutdown (`RUN-01`).
    Returns `(missionId, generation)` for runs that were still active (non-done) when drained. -/
def drainAllHarnessRuns (mgr : WarmHarnessManager)
    (beforeStop : String → UInt64 → IO Unit := fun _ _ => pure ()) : IO (Array (String × UInt64)) := do
  let runs ← mgr.runsRef.get
  let ws ← mgr.warmProcsRef.get
  let ag ← mgr.activeGroupsRef.get
  let mut ids : Array String := #[]
  let mut activeInterrupted : Array (String × UInt64) := #[]
  for (mid, ref) in runs do
    let st ← ref.get
    if !st.done && !st.stopping then
      beforeStop mid st.generation
      activeInterrupted := activeInterrupted.push (mid, st.generation)
    if !ids.contains mid then ids := ids.push mid
  for (mid, _) in ws do
    if !ids.contains mid then ids := ids.push mid
  for (mid, _) in ag do
    if !ids.contains mid then ids := ids.push mid
  for mid in ids do
    stopHarnessRun mgr mid
  return activeInterrupted

/-- Extract short summary label for a Claude tool call (`Bash`, `Edit`, `Write`, `Read`, etc.). -/
private def toolActivityLabel (toolName : String) (input : JVal) : String × Option String :=
  if toolName == "Bash" then
    let desc := (input.fieldStr? "description").getD ""
    let cmd := (input.fieldStr? "command").getD ""
    let lbl := if !desc.isEmpty then desc else if !cmd.isEmpty then (cmd.take 72).toString else "Bash"
    (lbl, if cmd.isEmpty then none else some ((cmd.take 160).toString))
  else if toolName == "Edit" || toolName == "Write" || toolName == "Read" then
    let fp := (input.fieldStr? "file_path").orElse (fun _ => input.fieldStr? "path") |>.getD ""
    let base := ((fp.splitOn "/").getLast?).getD fp
    (if base.isEmpty then toolName else s!"{toolName} {base}", if fp.isEmpty then none else some fp)
  else
    (toolName, none)

/-- Update `LocalRunState` from one parsed Claude NDJSON stdout object, returning `(textDelta, finishedTurn?, errMsg?)`. -/
private def ingestClaudeStdoutEvent
    (stRef : IO.Ref LocalRunState)
    (ev : JVal)
    (nowMs : UInt64)
    (skipLeadingZeroTurnResultRef : IO.Ref Bool) : IO (String × Bool × Option String) := do
  let ty := (ev.fieldStr? "type").getD ""
  if ty == "system" then
    if let some sid := (ev.fieldStr? "session_id").filter (!·.isEmpty) then
      stRef.modify fun s => { s with sessionId? := some sid }
    return ("", false, none)
  else if ty == "stream_event" then
    let inner := ev.fieldOrNull "event"
    let ity := (inner.fieldStr? "type").getD ""
    if ity == "content_block_delta" then
      let deltaObj := inner.fieldOrNull "delta"
      let dty := (deltaObj.fieldStr? "type").getD ""
      if dty == "text_delta" then
        let txt := (deltaObj.fieldStr? "text").getD ""
        if !txt.isEmpty then
          stRef.modify fun s => { s with text := s.text ++ txt }
          return (txt, false, none)
    return ("", false, none)
  else if ty == "assistant" then
    let msg := ev.fieldOrNull "message"
    let mut appendedDelta := ""
    if let some blocks := msg.fieldArr? "content" then
      let curState ← stRef.get
      let mut acts := curState.activities
      let mut curText := curState.text
      for b in blocks do
        let bty := (b.fieldStr? "type").getD ""
        if bty == "tool_use" then
          let tid := (b.fieldStr? "id").getD s!"tool-{acts.size + 1}"
          let tname := (b.fieldStr? "name").getD "Tool"
          let tin := b.fieldOrNull "input"
          let (lbl, det?) := toolActivityLabel tname tin
          if !acts.any (fun a => a.id == tid) then
            acts := acts.push {
              id := tid
              label := lbl
              kind := if tname == "Task" || tname == "Agent" then "agent" else "command"
              toolUseId? := some tid
              detail? := det?
              startedAt := nowMs
              updatedAt := nowMs
            }
        else if bty == "text" then
          let fullTxt := (b.fieldStr? "text").getD ""
          if !fullTxt.isEmpty && curText.isEmpty then
            curText := fullTxt
            appendedDelta := fullTxt
      stRef.modify fun s => { s with activities := acts, text := curText }
    return (appendedDelta, false, none)
  else if ty == "user" then
    let msg := ev.fieldOrNull "message"
    if let some blocks := msg.fieldArr? "content" then
      stRef.modify fun s => Id.run do
        let mut acts := s.activities
        for b in blocks do
          if (b.fieldStr? "type") == some "tool_result" then
            if let some tid := b.fieldStr? "tool_use_id" then
              let isErr := (b.fieldBool? "is_error").getD false
              acts := acts.map fun a =>
                if a.id == tid || a.toolUseId? == some tid then
                  { a with
                    done := true
                    failed := isErr
                    status := if isErr then "failed" else "completed"
                    updatedAt := nowMs
                    finishedAt? := some nowMs }
                else a
        return { s with activities := acts }
    return ("", false, none)
  else if ty == "result" then
    let cur ← stRef.get
    let numTurns := (ev.fieldNat? "num_turns").getD 1
    let isErr := (ev.fieldBool? "is_error").getD false
    let resTxt := (ev.fieldStr? "result").getD ""
    let canSkip ← skipLeadingZeroTurnResultRef.get
    if cur.resumed && canSkip && numTurns == 0 && !isErr && resTxt.trimAscii.toString.isEmpty && cur.text.isEmpty then
      skipLeadingZeroTurnResultRef.set false
      return ("", false, none)
    if let some sid := (ev.fieldStr? "session_id").filter (!·.isEmpty) then
      stRef.modify fun s => { s with sessionId? := some sid }
    let usageObj := ev.fieldOrNull "usage"
    let inTok? := (usageObj.fieldUInt64? "input_tokens").orElse (fun _ => ev.fieldUInt64? "input_tokens")
    let outTok? := (usageObj.fieldUInt64? "output_tokens").orElse (fun _ => ev.fieldUInt64? "output_tokens")
    let crTok? := (usageObj.fieldUInt64? "cache_read_input_tokens").orElse (fun _ => usageObj.fieldUInt64? "cache_read_tokens")
    let mdl? := ((ev.fieldStr? "model").orElse (fun _ => (ev.fieldOrNull "message").fieldStr? "model")).filter (!·.trimAscii.toString.isEmpty)
    if inTok?.isSome || outTok?.isSome || crTok?.isSome || mdl?.isSome then
      stRef.modify fun s => {
        s with
        model? := mdl?.orElse (fun _ => s.model?)
        inputTokens? := inTok?.orElse (fun _ => s.inputTokens?)
        outputTokens? := outTok?.orElse (fun _ => s.outputTokens?)
        cacheReadTokens? := crTok?.orElse (fun _ => s.cacheReadTokens?)
      }
    let mut delta := ""
    let stNow ← stRef.get
    if !resTxt.isEmpty && stNow.text.isEmpty then
      delta := resTxt
      stRef.modify fun s => { s with text := resTxt }
    if isErr then
      let errMsg := if resTxt.isEmpty then "Claude ended with an error" else resTxt
      return (delta, true, some errMsg)
    return (delta, true, none)
  else
    return ("", false, none)

/-- Read attachment files from `imagePaths` as `(mediaType, base64)` pairs for Claude's multimodal `user` turn. -/
private def loadClaudeImageBlocks (imagePaths : Array String) : IO (Array (String × String)) := do
  let mut out : Array (String × String) := #[]
  for p in imagePaths do
    let clean := p.trimAscii.toString
    if !clean.isEmpty && (← System.FilePath.pathExists clean) then
      if let .ok bytes ← (IO.FS.readBinFile clean).toBaseIO then
        if bytes.size <= 10 * 1024 * 1024 then
          out := out.push (guessImageMediaType clean, base64Encode bytes)
  return out

/-- Spawn or reuse a warm Claude Code process for `missionId` and dispatch a conversational turn over stdin! -/
private def launchOrReuseWarmClaude
    (mgr : WarmHarnessManager)
    (missionId : String)
    (binPath : String)
    (cwd : String)
    (prompt : String)
    (model? : Option String)
    (effort? : Option String)
    (sessionId? : Option String)
    (permMode : ClaudePermissionMode)
    (imagePaths : Array String)
    (stRef : IO.Ref LocalRunState)
    (extraEnv : Array (String × String) := #[]) (launchAllowed : IO Bool := pure true) : IO (Except String Unit) := do
  -- Plan prefix (`/plan ...`) automatically activates Claude's `plan` permission mode
  let trimmed := prompt.trimAscii.toString
  let (effectiveMode, effectivePrompt) :=
    if trimmed == "/plan" then (.plan, "Propose a clear step-by-step plan before making changes.")
    else if trimmed.startsWith "/plan " then (.plan, (trimmed.drop 6).trimAscii.toString)
    else (permMode, prompt)
  stRef.modify fun s => { s with permissionMode := effectiveMode }

  let imgBlocks ← loadClaudeImageBlocks imagePaths
  let existingWarm? ← mgr.registration.atomically do
    if !(← launchAllowed) then return none
    let ws ← mgr.warmProcsRef.get
    pure ((ws.find? (fun (k, _) => k == missionId)).map Prod.snd)

  -- Case 1: Reuse live warm Claude process in the same working directory!
  if let some entry := existingWarm?.filter (fun e => extraEnv.isEmpty && !e.proxied) then
    if (← entry.aliveRef.get) && entry.cwd == cwd then
      let prevMode ← entry.permissionModeRef.get
      if prevMode != effectiveMode then
        entry.permissionModeRef.set effectiveMode
        let modeId ← newUuidV4
        let _ ← writeWarmStdinLine entry (encodeSetPermissionModeRequest s!"orb-mode-{modeId}" effectiveMode)
      if let some mdl := model?.filter (!·.trimAscii.toString.isEmpty) then
        let mdlId ← newUuidV4
        let _ ← writeWarmStdinLine entry (encodeSetModelRequest s!"orb-mdl-{mdlId}" mdl)
      let ok ← writeWarmStdinLine entry (encodeClaudeUserTurn effectivePrompt imgBlocks)
      if ok then
        return .ok ()
      -- Warm pipe closed; clean up and respawn seamlessly with `--resume`
      -- The reader owns both descriptors. Stop may already have removed this entry.

  -- Case 2: Spawn a fresh warm Claude process (`sh -c 'cd "$1" && exec "$2" ...'`)
  let (sid, isResume) ← match sessionId?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
    | some existingSid => pure (existingSid, true)
    | none =>
      let freshUuid ← newUuidV4
      pure (freshUuid, false)
  stRef.modify fun s => { s with sessionId? := some sid, resumed := isResume }

  let claudeArgs := buildWarmClaudeArgs effectiveMode model? effort? sid isResume
  let envPairs ← currentEnvPairs
  let mut envStrs : Array String := #[]
  for (k, v) in envPairs do
    if k != "CLAUDECODE" && k != "SANDBOXED_SH_MISSION_ID" && !extraEnv.any (fun (ek, _) => ek == k) then
      envStrs := envStrs.push s!"{k}={v}"
  if !missionId.trimAscii.isEmpty && !extraEnv.any (fun (ek, _) => ek == "SANDBOXED_SH_MISSION_ID") then
    envStrs := envStrs.push s!"SANDBOXED_SH_MISSION_ID={missionId.trimAscii.toString}"
  for (k, v) in extraEnv do
    envStrs := envStrs.push s!"{k}={v}"
  -- Use `/bin/sh -c 'cd "$1" && shift && exec "$@"' sh <cwd> <binPath> <claudeArgs...>` so child starts cleanly in `cwd`
  -- Keep Claude's stderr (otherwise discarded) so a startup failure has a visible reason.
  -- A private mkstemp file, not a fixed `/tmp` name another user (or run) may already own.
  let (_, stderrFp) ← IO.FS.createTempFile
  let stderrPath := stderrFp.toString
  let shArgs := #["-c", "umask 077; f=\"$1\"; shift; cd \"$1\" && shift && exec \"$@\" 2>\"$f\"", "sh", stderrPath, cwd, binPath] ++ claudeArgs
  let writeMu ← Std.Mutex.new ()
  let readerExitedRef ← IO.mkRef false
  let aliveRef ← IO.mkRef true
  let pendingReqsRef ← IO.mkRef (#[] : Array PendingControlRequest)
  let implementPlanRef ← IO.mkRef false
  let permModeRef ← IO.mkRef effectiveMode
  let makeEntry := fun (g : HarnessProcessGroup) => ({
    missionId := missionId
    binPath := binPath
    cwd := cwd
    toHarnessProcessGroup := g
    writeMu := writeMu
    aliveRef := aliveRef
    pendingReqsRef := pendingReqsRef
    implementPlanRef := implementPlanRef
    permissionModeRef := permModeRef
    readerExitedRef := readerExitedRef
    proxied := !extraEnv.isEmpty
  } : WarmClaudeEntry)
  let registered : Except String WarmClaudeEntry ← mgr.registration.atomically do
    if !(← launchAllowed) then return .error "launch_fenced"
    match ← (spawnPgrp "/bin/sh" shArgs envStrs (pipeStdin := true) (nullStdio := true) (pipeStdout := true)).toBaseIO with
    | .error e => return .error s!"Failed to start Claude Code: {e}"
    | .ok sp =>
      let entry := makeEntry (← ownGroup sp)
      mgr.mu.atomically do
        let ws ← mgr.warmProcsRef.get
        mgr.warmProcsRef.set ((ws.filter (fun (k, _) => k != missionId)).push (missionId, entry))
      return .ok entry
  let .ok entry := registered | do
    try IO.FS.removeFile stderrPath catch _ => pure ()
    return registered.map fun _ => ()

  -- Background stdout NDJSON stream reader for the lifetime of this warm process
  discard <| IO.asTask (prio := .dedicated) do
    let skipZeroRef ← IO.mkRef isResume
    let mut lineBuf := ByteArray.empty
    let mut keepLoop := true
    while keepLoop do
      match ← (readFdChunk entry.stdoutFd 16384).toBaseIO with
      | .error _ => keepLoop := false
      | .ok chunk =>
        if chunk.isEmpty then
          keepLoop := false
        else
          let (rawLines, rem) := drainNewlineByteLines (lineBuf ++ chunk)
          lineBuf := rem
          for rawLn in rawLines do
            let ln := rawLn.trimAscii.toString
            if !ln.isEmpty then
              if let .ok ev := OrbBin.Json.parse ln then
                let cb ← getCallbacksFor mgr missionId
                let nowSec ← nowEpoch
                stRef.modify fun s => { s with lastProgressEpoch := nowSec }
                if let some ctrlReq := parseClaudeControlRequest? ev then
                  entry.writeMu.atomically do
                    let ps ← entry.pendingReqsRef.get
                    entry.pendingReqsRef.set (ps.push ctrlReq)
                  cb.onStructuredEvent "tool_call" (.obj #[
                    ("tool_call_id", .str ctrlReq.requestId),
                    ("name", .str "ui_native_request"),
                    ("args", .obj #[
                      ("method", .str ctrlReq.method),
                      ("params", ctrlReq.uiParams)
                    ])
                  ])
                  cb.onControlRequest ctrlReq
                else
                  let nowMs := nowSec * 1000
                  let (delta, turnDone, err?) ← ingestClaudeStdoutEvent stRef ev nowMs skipZeroRef
                  let snap ← stRef.get
                  if !delta.isEmpty then
                    cb.onStructuredEvent "text_delta" (.obj #[("content", .str snap.text)])
                  cb.onOutputEvent (.obj #[
                    ("text", .str delta),
                    ("reset", .bool false),
                    ("activities", .arr (snap.activities.map LocalActivityItem.toJVal))
                  ])
                  if turnDone then
                    let shouldImplement ← entry.implementPlanRef.modifyGet fun v => (v, false)
                    if shouldImplement && err?.isNone then
                      -- User accepted `ExitPlanMode`: switch to `bypassPermissions` and continue seamlessly!
                      let _ ← writeWarmStdinLine entry (encodeSetPermissionModeRequest "orb-execute" .bypassPermissions)
                      let _ ← writeWarmStdinLine entry (encodeClaudeUserTurn "Implement the approved plan.")
                    else
                      -- Post-turn git checkpoint capture (`Turn 1` after turn 1, `Turn 2` after turn 2, etc.)
                      let nextTurnIdx := snap.turnCount + 1
                      discard <| captureCheckpoint cwd missionId nextTurnIdx s!"post-{snap.generation}" s!"Turn {nextTurnIdx}"
                      stRef.modify fun s =>
                        { s with
                          done := true
                          exitCode? := some (if err?.isSome then 1 else 0)
                          error? := err?
                          turnCount := s.turnCount + 1 }
                      let doneSnap ← stRef.get
                      if !doneSnap.text.isEmpty && err?.isNone then
                        cb.onStructuredEvent "assistant_message" (.obj #[("content", .str doneSnap.text)])
                      if let some em := err? then
                        cb.onStructuredEvent "error" (.obj #[("message", .str em)])
                      cb.onOutputEvent (.obj #[
                        ("text", .str ""),
                        ("reset", .bool false),
                        ("activities", .arr (doneSnap.activities.map LocalActivityItem.toJVal)),
                        ("state", doneSnap.toPollJVal)
                      ])
                      cb.onTurnFinished doneSnap
    -- EOF on stdout: reap child process and mark current turn done if still active
    entry.aliveRef.set false
    closeFdRaw entry.stdoutFd
    -- Keep the PID visible to Stop until exit: closing stdout doesn't imply
    -- the child exited or that a writer blocked on its stdin can finish.
    let rawExit ← entry.waitExit
    entry.writeMu.atomically do closeFdRaw entry.stdinFd
    mgr.mu.atomically do
      let ws ← mgr.warmProcsRef.get
      mgr.warmProcsRef.set (← ws.filterM fun (_, e) => return !(← e.state.ptrEq entry.state))
    let curSnap ← stRef.get
    if !curSnap.done then
      let exitInt : Int := Int.ofNat rawExit.toNat
      let stderrTail ← do
        try
          let raw ← IO.FS.readFile stderrPath
          let t := raw.trimAscii.toString
          pure (if t.length > 600 then (t.drop (t.length - 600)).toString else t)
        catch _ => pure ""
      let errMsg? :=
        if rawExit == 0 then none
        else if stderrTail.isEmpty then some s!"Claude Code exited (code {rawExit})"
        else some s!"Claude Code exited (code {rawExit}): {stderrTail}"
      stRef.modify fun s => { s with done := true, exitCode? := some exitInt, error? := errMsg? }
      let finalSnap ← stRef.get
      let cb ← getCallbacksFor mgr missionId
      cb.onOutputEvent (.obj #[
        ("text", .str ""),
        ("reset", .bool false),
        ("state", finalSnap.toPollJVal)
      ])
      cb.onTurnFinished finalSnap
    try IO.FS.removeFile stderrPath catch _ => pure ()
    entry.readerExitedRef.set true
  -- Stop can now see and kill the child even if the peer never drains stdin.
  let _ ← writeWarmStdinLine entry (encodeInitializeRequest "orb-init")
  if !(← writeWarmStdinLine entry (encodeClaudeUserTurn effectivePrompt imgBlocks)) then
    return .error "Claude Code closed stdin before receiving prompt"
  return .ok ()

/-- Normalize an Antigravity model + optional effort for `agy` CLI 1.5+ (where Carbon, Argon,
    and Neon bake effort into `gemini-4-{carbon,argon,neon}-{low,medium,high}`). -/
def normalizeAntigravityCliModel (rawModel : String) (eff? : Option String) : String × Option String :=
  let m0 := rawModel.trimAscii.toString
  let m := if m0.startsWith "antigravity/" then (m0.drop 12).toString else m0
  let cleanEff? := eff?.map (·.trimAscii.toString.toLower) |>.filter (fun s => !s.isEmpty)
  let (baseKind?, variantLvl?) : Option String × Option String :=
    if m == "gemini-4-carbon" || m == "gemini-4-carbon-eap" || m == "agy-model" then
      (some "gemini-4-carbon", none)
    else if m == "gemini-4-argon" || m == "gemini-4-argon-eap" || m == "agy-demo" then
      (some "gemini-4-argon", none)
    else if m == "gemini-4-neon" || m == "gemini-4-neon-eap" then
      (some "gemini-4-neon", none)
    else match antigravityTierVariant? m with
      | some (base, lvl) => (some base, some lvl)
      | none => (none, none)
  match baseKind? with
  | some base =>
    let lvl := match cleanEff?.orElse (fun _ => variantLvl?) with
      | some "low" => "low"
      | some "medium" => "medium"
      | some _ => "high"
      | none => defaultModelEffort
    (s!"{base}-{lvl}", none)
  | none => (m, cleanEff?)

/-- Detect OpenCode auto-compaction summary blocks (`## Objective` ... `## Next Move` ... `## Relevant Files`)
    so they are never concatenated into assistant answers. -/
def isOpenCodeCompactionSummary (text : String) : Bool :=
  let t := text.trimAscii.toString
  (t.startsWith "## Objective\n" || t.startsWith "## Objective\r\n") &&
  (((t.splitOn "\n## Next Move").length > 1 && (t.splitOn "\n## Relevant Files").length > 1) ||
   (t.splitOn "Continue if you have next steps, or stop and ask for clarification if you are unsure how to proceed.").length > 1)

/-- Structured result extracted from a single stdout line of a one-shot CLI harness (`opencode`, `codex`, `grok`, etc.). -/
structure OneShotLineParsed where
  sessionId?       : Option String := none
  /-- A complete Codex assistant message, distinct from partial text frames. -/
  wholeMessage     : Bool := false
  finalTextFallback : Bool := false
  textDelta        : String := ""
  errorMsg?        : Option String := none
  activity?        : Option LocalActivityItem := none
  thinking?        : Option String := none
  /-- `thinking?` is a piece of a thought still being streamed (Pi, OpenCode over ACP). -/
  thinkingChunk    : Bool := false
  /-- ID of a completed Codex assistant item or an OpenCode ACP message chunk. -/
  messageId?       : Option String := none
  isChunk          : Bool := false
  model?           : Option String := none
  inputTokens?     : Option UInt64 := none
  outputTokens?    : Option UInt64 := none
  cacheReadTokens? : Option UInt64 := none
  deriving Repr, BEq, Inhabited

/-- Append `parsed.textDelta` to `prevText`: returns `(piece, nextLastMessageId?)`.
    Separate complete Codex messages, OpenCode text parts, and distinct Antigravity response steps
    with a paragraph break; chunks from the same message/step remain contiguous. -/
def joinHarnessText (harness prevText : String) (lastMessageId? : Option String)
    (parsed : OneShotLineParsed) : String × Option String :=
  let boundary := (harness == "opencode" || harness == "antigravity" || parsed.wholeMessage) &&
    !prevText.isEmpty && !prevText.endsWith "\n" && !parsed.textDelta.startsWith "\n"
  if parsed.finalTextFallback && !prevText.isEmpty then ("", lastMessageId?)
  else if parsed.isChunk then
    let newStep := parsed.messageId? != lastMessageId?
    let sep :=
      if !newStep || prevText.isEmpty || parsed.textDelta.startsWith "\n" then ""
      else if harness == "antigravity" && lastMessageId?.isSome then
        if prevText.endsWith "\n\n" then "" else if prevText.endsWith "\n" then "\n" else "\n\n"
      else if boundary then "\n\n"
      else ""
    (sep ++ parsed.textDelta, parsed.messageId?)
  else
    ((if boundary then "\n\n" else "") ++ parsed.textDelta, none)

/-- Tracks the last two un-interrupted response steps/items in a one-shot turn so a verbatim
    Goal completion echo (`stepB == stepA ++ "\n<!-- GOAL_COMPLETE -->"`) folds cleanly at
    turn settlement without altering intermediate reports, tool boundaries, or live deltas. -/
structure GoalEchoTracker where
  prefixBeforePrev : String := ""
  prevStep         : String := ""
  currPrefix       : String := ""
  currStep         : String := ""
  currId?          : Option String := none
  toolAfterCurr    : Bool := false
  deriving Repr, BEq

def stepGoalEchoTracker (tr : GoalEchoTracker) (priorFull : String) (parsed : OneShotLineParsed)
    (piece : String) : GoalEchoTracker :=
  let tr := if parsed.activity?.isSome && !tr.currStep.isEmpty then { tr with toolAfterCurr := true } else tr
  if parsed.finalTextFallback || piece.isEmpty || parsed.textDelta.isEmpty then tr
  else if parsed.isChunk then
    if tr.currId?.isSome && parsed.messageId? == tr.currId? && !tr.toolAfterCurr then
      { tr with currStep := tr.currStep ++ parsed.textDelta }
    else if tr.toolAfterCurr || tr.currStep.isEmpty then
      { prefixBeforePrev := priorFull, prevStep := "", currPrefix := priorFull,
        currStep := parsed.textDelta, currId? := parsed.messageId?, toolAfterCurr := false }
    else
      { prefixBeforePrev := tr.currPrefix, prevStep := tr.currStep, currPrefix := priorFull,
        currStep := parsed.textDelta, currId? := parsed.messageId?, toolAfterCurr := false }
  else if parsed.wholeMessage then
    if tr.toolAfterCurr || tr.currStep.isEmpty then
      { prefixBeforePrev := priorFull, prevStep := "", currPrefix := priorFull,
        currStep := parsed.textDelta, currId? := parsed.messageId?, toolAfterCurr := false }
    else
      { prefixBeforePrev := tr.currPrefix, prevStep := tr.currStep, currPrefix := priorFull,
        currStep := parsed.textDelta, currId? := parsed.messageId?, toolAfterCurr := false }
  else
    tr

def finalizeGoalEchoText (fullText : String) (tr : GoalEchoTracker) : String := Id.run do
  if tr.toolAfterCurr || tr.prevStep.isEmpty || tr.currStep.isEmpty then return fullText
  unless hasAcpGoalCompletionMarker tr.currStep do return fullText
  let echoed := tr.prevStep.trimAsciiEnd.toString
  if echoed.isEmpty || !tr.currStep.startsWith echoed then return fullText
  let suffix := (tr.currStep.drop echoed.length).toString
  unless suffix.startsWith "\n" || suffix.startsWith "\r\n" do return fullText
  if suffix.trimAscii.toString != acpGoalCompletionMarker then return fullText
  if !fullText.endsWith tr.currStep || !fullText.startsWith tr.currPrefix then return fullText
  let candidate := tr.prefixBeforePrev ++ echoed ++ suffix
  if !hasAcpGoalCompletionMarker candidate then return fullText
  return candidate

/-- Options consumed before Antigravity's piped print-mode stdin prompt.
    `disableSlashCommands` defaults to `true` so mid-sentence `/goal` mentions in prose (and remote
    Core-emulated `[Goal mode]` turns) are sent as literal text instead of arming `agy`'s Stop Hook. -/
def antigravityCliOptions (model : String) (effort? sessionId? : Option String)
    (skipPermissions : Bool := true) (disableSlashCommands : Bool := true) : Array String := Id.run do
  let (mdl, eff?) := normalizeAntigravityCliModel model effort?
  let mut args := #[]
  if !mdl.isEmpty then args := #["--model", mdl]
  if let some e := eff? then args := args ++ #["--effort", e]
  if let some sid := sessionId? then args := args ++ #["--conversation", sid]
  if skipPermissions then args := args.push "--dangerously-skip-permissions"
  if disableSlashCommands then args := args.push "--disable-slash-commands"
  return args ++ #["--output-format", "stream-json"]

/-- `agy`'s built-in `schedule` tool (a cron or timer) keeps a print-mode run alive until the cron
    ends, so the turn never finishes and Core's hung-run watchdog stops it an hour later. `agy` has
    no setting that removes a built-in tool (`--settings` permission rules cover only commands,
    files, URLs and MCP tools), so every Orb turn installs this user-level `PreToolUse` hook: the
    call fails at once with a reason that names Orb's `schedule_wakeup`, and the turn ends normally.
    Claude Code's equivalent is `--disallowedTools CronCreate,CronDelete,CronList`. -/
private def antigravityHooksJson (remote : Bool) : String :=
  let deny := fun (reason : String) => "echo " ++ shellSingleQuote (renderCompact (.obj #[
    ("decision", .str "deny"), ("reason", .str reason)]))
  let handler := fun (matcher command : String) => JVal.obj #[
    ("matcher", .str matcher), ("hooks", .arr #[.obj #[("command", .str command)]])]
  let schedule := handler "^schedule$" (deny ("Orb does not allow the schedule tool: its cron keeps this turn running " ++
    "until Orb stops it. To continue later, call the sandboxed MCP tool schedule_wakeup instead."))
  -- A maximum-sized local worker shares the parent's memory and stdout watchdog.
  -- https://antigravity.google/docs/hooks/ documents toolCall.args.Subagents, while
  -- single-subagent invoke_subagent calls pass top-level toolCall.args.TypeName.
  -- Accept either shape only when every target is read-only `research`; fail closed otherwise.
  let route := deny ("Use start_mission with notify_parent=true for each worker so Orb can track its progress " ++
    "and give it a separate resource budget. Read-only research subagents may run locally.")
  let research := "import json,sys; a=json.load(sys.stdin)['toolCall']['args']; s=a.get('Subagents'); " ++
    "ok=(isinstance(s,list) and bool(s) and all(isinstance(x,dict) and x.get('TypeName')=='research' for x in s)) " ++
    "if 'Subagents' in a else (a.get('TypeName')=='research'); sys.exit(0 if ok else 1)"
  let check := "if python3 -I -c " ++ shellSingleQuote research ++
    " 2>/dev/null; then echo '{}'; else " ++ route ++ "; fi"
  let handlers := if remote then
      #[schedule, handler "^invoke_subagent$" check, handler "^run_workflow$" route]
    else #[schedule]
  renderCompact (.obj #[("orb-no-schedule", .obj #[("PreToolUse", .arr handlers)])])

def antigravityNoScheduleHooksJson : String := antigravityHooksJson false

/-- Shell step that atomically writes the remote tool hooks to
    `$HOME/.gemini/config/hooks.json` (`0600`) before a remote `agy` turn. -/
def antigravityNoScheduleHooksPrelude : String :=
  "(umask 077; mkdir -p \"$HOME/.gemini/config\" && " ++
  "printf '%s\\n' " ++ shellSingleQuote (antigravityHooksJson true) ++
  " > \"$HOME/.gemini/config/.hooks.json.$$\" && " ++
  "mv -f \"$HOME/.gemini/config/.hooks.json.$$\" \"$HOME/.gemini/config/hooks.json\") || exit 1; "

/-- A one-shot CLI launch: its arguments, and the prompt it reads from standard input.
    The prompt is never an argument for the harnesses that can read it from stdin: Linux caps
    one exec argument at 128 KiB (`MAX_ARG_STRLEN`) and a turn prompt can be larger
    (`docs/specs/harness-prompt-transport.md`). -/
structure OneShotInvocation where
  args         : Array String
  stdinPrompt? : Option String := none
  deriving Repr, BEq

/-- Build the CLI invocation for non-Claude local harnesses (`codex`, `opencode`, `antigravity`,
    `grok`, `pi`, `vibe`). Every harness except `vibe` and custom CLIs reads the prompt from stdin. -/
def buildOneShotHarnessInvocation
    (harness : String)
    (prompt : String)
    (model? : Option String)
    (effort? : Option String)
    (sessionId? : Option String)
    (permissionMode : ClaudePermissionMode := .bypassPermissions)
    (imagePaths : Array String := #[]) : OneShotInvocation := Id.run do
  let mdl? := model?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let eff? := effort?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  let sid? := sessionId?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  if harness == "codex" then
    let mut args := #["exec", "--json", "--dangerously-bypass-approvals-and-sandbox", "--skip-git-repo-check"]
    if let some m := mdl? then
      let bare := if m.startsWith "openai/" then (m.drop 7).toString else m
      args := args ++ #["-m", bare]
    if let some e := eff? then
      args := args ++ #["-c", s!"model_reasoning_effort=\"{e}\""]
    for img in imagePaths do
      let cleanImg := img.trimAscii.toString
      if !cleanImg.isEmpty then args := args ++ #["-i", cleanImg]
    if let some s := sid? then
      args := args ++ #["resume", s]
    -- `-` reads the prompt from stdin.
    return { args := args.push "-", stdinPrompt? := some prompt }
  else if harness == "opencode" then
    let isPlan := OrbBin.GoogleAiPlan.isPlanModel (mdl?.getD "")
    let mut args :=
      if isPlan then #["run", "--standalone", "--format", "json", "--thinking", "--auto"]
      else #["run", "--format", "json", "--auto"]
    let trimmedPrompt := prompt.trimAscii.toString
    let isPlanPrompt := trimmedPrompt == "/plan" || trimmedPrompt.startsWith "/plan "
    if permissionMode == .plan || isPlanPrompt then
      args := args ++ #["--agent", "plan"]
    if let some m := mdl? then
      args := args ++ #["--model", m]
    if let some s := sid? then
      if s.startsWith "ses_" then
        args := args ++ #["--session", s]
    for img in imagePaths do
      let cleanImg := img.trimAscii.toString
      if !cleanImg.isEmpty then
        args := args ++ #["--file", cleanImg]
    let delivered := if isPlanPrompt && trimmedPrompt.length > 6 then (trimmedPrompt.drop 6).trimAscii.toString else prompt
    -- `opencode run` without a message argument reads it from stdin.
    return { args, stdinPrompt? := some delivered }
  else if harness == "antigravity" then
    let isGoalPrompt := match parseGoalPrompt? prompt with | some o => !o.isEmpty | none => false
    -- `agy` runs a piped prompt in print mode; `--print=` would put it in argv.
    -- Only canonical `/goal <objective>` turns enable `agy`'s print-mode slash-command expansion.
    return { args := antigravityCliOptions (mdl?.getD "") eff? sid?
               (skipPermissions := permissionMode != .plan) (disableSlashCommands := !isGoalPrompt),
             stdinPrompt? := some prompt }
  else if harness == "grok" then
    let mut args := #["--always-approve", "--no-plan", "--output-format", "streaming-json"]
    if let some m := mdl? then args := args ++ #["--model", m]
    if let some s := sid? then args := args ++ #["--resume", s]
    return { args := args ++ #["--prompt-file", "/dev/stdin"], stdinPrompt? := some prompt }
  else if harness == "pi" then
    let mut args := #["--mode", "json", "-p"]
    if let some m := mdl? then
      -- Plan models are Pi's own provider (`google-ai-ultra/…`), straight to Google; every other
      -- model is Orb's router (`orb/…`).
      let cleanM := if m.startsWith "orb/" || OrbBin.GoogleAiPlan.isPlanModel m then m else s!"orb/{m}"
      args := args ++ #["--model", cleanM]
    if let some e := eff? then
      args := args ++ #["--thinking", e]
    if let some s := sid? then
      args := args ++ #["--session", s]
    -- Plan mode is the read-only built-in tool set. Pi itself has no `--plan`: only Orb's Pi
    -- extension defines it, and a local turn may run without that extension (`pi` exits 1
    -- with "Unknown option: --plan").
    if permissionMode == .plan then
      args := args ++ #["--tools", "read,grep,find,ls"]
    for img in imagePaths do
      let cleanImg := img.trimAscii.toString
      if !cleanImg.isEmpty then args := args.push s!"@{cleanImg}"
    -- `pi -p` prepends piped stdin to the message.
    return { args, stdinPrompt? := some prompt }
  else
    -- `vibe` or custom CLI. `vibe -p` reopens `/dev/tty` after reading stdin, which a headless
    -- run does not have, so its prompt stays an argument.
    return { args := bindFlagPromptArg "--prompt" prompt }

/-- Private (`0600`, `mkstemp`) file holding a one-shot prompt; the launch shell opens it as
    stdin and unlinks it before starting the harness. -/
def writeOneShotPromptFile (prompt : String) : IO System.FilePath := do
  let (h, path) ← IO.FS.createTempFile
  try
    h.write prompt.toUTF8
    h.flush
  catch e =>
    discard <| (IO.FS.removeFile path).toBaseIO
    throw e
  return path

/-- Where a spooled one-shot run keeps its stderr: next to its `<id>.jsonl` spool. -/
def oneShotStderrPath (spoolPath : String) : String :=
  (if spoolPath.endsWith ".jsonl" then (spoolPath.dropEnd 6).toString else spoolPath) ++ ".stderr"

/-- Bound individual tool outputs retained by Codex. The original source and job log
    remain available for smaller reads. Shared by Core and remote launches. -/
def codexOutputBudget : String := "tool_output_token_limit=4096"

/-- Process receipt, never inferred from a tool's exit status or a transcript string. -/
def isCodexCrash (harness : String) (code : Option Int) : Bool :=
  harness == "codex" && code == some 101

def codexCrashMessage : String :=
  "Codex exited unexpectedly (code 101). Review the last command and workspace changes before resuming. " ++
  "For large files, read smaller ranges or filter the output."

def codexCrashVerdict : String × String := ("blocked", "codex_exit_101")

def codexCrashPayload : JVal :=
  .obj #[("message", .str codexCrashMessage), ("code", .str codexCrashVerdict.2), ("retryable", .bool false)]

private def oneShotErrorPayload (snap : LocalRunState) (message : String) : JVal :=
  if isCodexCrash snap.harness snap.exitCode? then codexCrashPayload
  else .obj #[("message", .str message)]

/-- The error of a harness that exited with `code`: "pi exited with code 1", followed by what it
    said (`tail`, already scrubbed) when there is any. -/
def exitErrorText (harness : String) (code : Int) (tail : String) : String :=
  if isCodexCrash harness (some code) then codexCrashMessage
  else if tail.isEmpty then s!"{harness} exited with code {code}" else s!"{harness} exited with code {code}: {tail}"

/-- The last `maxLines` lines of a harness's output log that a person can read (protocol JSON
    records skipped), secrets scrubbed and bounded (`OrbBin.Redact.stderrTail`); `""` when none. -/
def logErrorTail (raw : String) (maxLines : Nat := 3) : String :=
  let lines := ((OrbBin.Redact.scrubSecrets raw).splitOn "\n").map (·.trimAscii.toString)
    |>.filter fun l => !l.isEmpty && !l.startsWith "{"
  OrbBin.Redact.stderrTail ("\n".intercalate (lines.drop (lines.length - maxLines))) 400

/-- The error of a one-shot harness turn that exited non-zero: its code and the scrubbed, bounded
    tail of its stderr (`OrbBin.Redact.stderrTail`), so a failed turn never reads only "exited with
    code 1". The stderr file is removed once read. -/
def oneShotExitError (harness : String) (code : UInt32) (errPath? : Option String)
    (prior? : Option String := none) : IO (Option String) := do
  let crash := isCodexCrash harness (some (Int.ofNat code.toNat))
  let tail ← match errPath? with
    | some p => do
      let t ← if crash || code == 0 || prior?.isSome then pure ""
        else try pure (OrbBin.Redact.stderrTail (← IO.FS.readFile p)) catch _ => pure ""
      discard <| (IO.FS.removeFile p).toBaseIO
      pure t
    | none => pure ""
  if crash then return some codexCrashMessage
  if code == 0 || prior?.isSome then return prior?
  return some (exitErrorText harness (Int.ofNat code.toNat) tail)

/-- Bounded error text of a failed tool call: an explicit error string, else the first text block of `content`. -/
def toolErrorText? (errField? : Option String) (content : JVal) : Option String :=
  let fromContent? := (content.asArr?.getD #[]).findSome? fun blk =>
    ((blk.fieldOrNull "content").fieldStr? "text").orElse (fun _ => blk.fieldStr? "text")
  (errField?.orElse (fun _ => fromContent?)).filter (!·.trimAscii.toString.isEmpty) |>.map (fun e => (e.take 500).toString)

private def compactionActivity (id status text : String) : OneShotLineParsed :=
  let running := status == "in_progress"
  let failed := status == "failed" || status == "cancelled"
  let aid := s!"compaction-{id}"
  { activity? := some {
      id := aid, toolUseId? := some aid, kind := "tool",
      label := if running then "Compacting conversation" else if failed then "Compaction interrupted" else "Compacted conversation",
      status := if running then "running" else if failed then "failed" else "completed",
      done := !running, failed, result? := if text.isEmpty then none else some (text.take OrbBin.OpenCodeCompaction.maxSummaryChars).toString } }

/-- Map one OpenCode ACP `session/update` payload onto the shared line result. -/
def parseOpenCodeAcpUpdate (u : JVal) : OneShotLineParsed :=
  let kind := (u.fieldStr? "sessionUpdate").getD ""
  let text := ((u.fieldOrNull "content").fieldStr? "text").getD ""
  if kind == "compaction_update" then
    let summary := (u.fieldArr? "summary").getD #[] |>.filterMap (·.fieldStr? "text")
    compactionActivity ((u.fieldStr? "compactionId").getD "") ((u.fieldStr? "status").getD "") (String.intercalate "\n" summary.toList)
  else if kind == "agent_message_chunk" then
    let clean := if isOpenCodeCompactionSummary text then "" else text
    { textDelta := clean, isChunk := true, messageId? := u.fieldStr? "messageId" }
  else if kind == "agent_thought_chunk" then
    { thinking? := if text.isEmpty then none else some text, thinkingChunk := true }
  else if kind == "tool_call" || kind == "tool_call_update" then
    match (u.fieldStr? "toolCallId").filter (!·.isEmpty) with
    | none => {}
    | some aid =>
      let stStr := (u.fieldStr? "status").getD "pending"
      let isDone := stStr == "completed" || stStr == "failed"
      let isFailed := stStr == "failed"
      let acpKind := (u.fieldStr? "kind").getD ""
      -- Updates often carry only a `title` (the command line); keep the tool name stable.
      let label := (u.fieldStr? "name").getD
        (if acpKind == "execute" then "shell" else (u.fieldStr? "title").getD "tool")
      let input := u.fieldOrNull "rawInput"
      let detail? :=
        (input.fieldStr? "command")
          |>.orElse (fun _ => input.fieldStr? "filePath")
          |>.orElse (fun _ => input.fieldStr? "path")
          |>.orElse (fun _ => input.fieldStr? "pattern")
          |>.orElse (fun _ => input.fieldStr? "url")
          |>.orElse (fun _ => (u.fieldStr? "title").filter (· != label))
      let kindStr :=
        if acpKind == "execute" then "command"
        else if acpKind == "read" || acpKind == "search" then "read"
        else if acpKind == "edit" || acpKind == "delete" || acpKind == "move" then "edit"
        else "tool"
      { activity? := some {
          id := aid
          label := label
          done := isDone
          failed := isFailed
          kind := kindStr
          toolUseId? := some aid
          detail? := detail?.map (fun d => (d.take 240).toString)
          error? := if isFailed then toolErrorText? ((u.fieldOrNull "rawOutput").fieldStr? "error") (u.fieldOrNull "content") else none
          status := if isFailed then "failed" else if isDone then "completed" else "running"
        } }
  else {}

/-- Parse an Antigravity CLI `"Resets in <N>d<N>h<N>m<N>s"` duration (e.g. `"Resets in 131h28m56s."`)
    into seconds. Returns `none` when no valid duration phrase is present. -/
def parseAntigravityQuotaResetSecs? (diagnostic : String) : Option UInt64 := Id.run do
  let lower := diagnostic.toLower
  let parts := lower.splitOn "resets in "
  if parts.length < 2 then return none
  let tail := (parts.drop 1).headD ""
  let mut total : UInt64 := 0
  let mut cur : UInt64 := 0
  let mut hasDigit := false
  let mut hasUnit := false
  for c in tail.toList do
    if c.isDigit then
      cur := cur * 10 + (c.toNat - '0'.toNat).toUInt64
      hasDigit := true
    else if hasDigit && (c == 'd' || c == 'h' || c == 'm' || c == 's') then
      let mult : UInt64 := match c with
        | 'd' => 86400
        | 'h' => 3600
        | 'm' => 60
        | _ => 1
      total := total + cur * mult
      cur := 0
      hasDigit := false
      hasUnit := true
    else if c == ' ' then
      if hasUnit && !hasDigit then pure () else break
    else
      break
  if hasUnit && total > 0 then some total else none

/-- Extract a sanitized `"<N>d<N>h<N>m<N>s"` reset duration token from `"Resets in ..."`. -/
private def extractAntigravityResetToken? (diagnostic : String) : Option String := Id.run do
  let lower := diagnostic.toLower
  let parts := lower.splitOn "resets in "
  if parts.length < 2 then return none
  let tail := (parts.drop 1).headD ""
  let mut chars : List Char := []
  for c in tail.toList do
    if c.isDigit || c == 'd' || c == 'h' || c == 'm' || c == 's' then
      chars := c :: chars
    else
      break
  let tok := String.ofList chars.reverse
  if tok.isEmpty || (parseAntigravityQuotaResetSecs? ("resets in " ++ tok)).isNone then none
  else some tok

/-- True when an Antigravity CLI error indicates per-account quota exhaustion (`429 RESOURCE_EXHAUSTED`). -/
def isAntigravityQuotaError (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  lower.contains "resource_exhausted" ||
  lower.contains "individual quota reached" ||
  lower.contains "quota reached" ||
  lower.contains "quota_exhausted" ||
  lower.contains "quota_exceeded" ||
  lower.contains "model_capacity_exhausted" ||
  lower.contains "exhausted your capacity" ||
  lower.contains "credits exhausted" ||
  lower.contains "exhausted its credits" ||
  lower.contains "out of credits" ||
  lower.contains "no remaining credits" ||
  (lower.contains "429" && (lower.contains "quota" || lower.contains "rate limit" || lower.contains "credit"))

/-- Orb, not Google, refused one of `agy`'s calls: the loopback relay of
    `antigravity_native_launch.py` (its `orb_local_relay_refused` marker, or Python's default
    `Error response` page from relays before the marker), or Core's native gateway (its
    `native_*` codes). Such a refusal says nothing about the Google account, so it is never
    read as a verification request or a quota hit. -/
def antigravityOrbRefusal? (diagnostic : String) : Option String :=
  let lower := diagnostic.toLower
  let coreCodes := ["invalid_native_grant", "native_vpn_route_required", "native_transport_unavailable",
    "native_model_mismatch", "native_account_unavailable", "native_mission_unavailable",
    "native_upstream_unavailable", "native_owner_unavailable"]
  -- Core's `local_client_outdated`: its message, as written.
  let outdatedAt := ((lower.splitOn "your orb desktop is out of date").head?.getD lower).length
  if outdatedAt < lower.length then
    -- The message holds no quote; stop at the one closing a JSON-escaped diagnostic.
    some ((((diagnostic.drop outdatedAt).toString.takeWhile (· != '"')).toString.take 200).toString.trimAscii.toString)
  -- The decoder may see the text JSON-escaped, so the two words of the HTML page are matched apart.
  else if lower.contains "orb_local_relay_refused" || (lower.contains "html response" && lower.contains "error response") then
    some ("Orb's local Antigravity relay refused agy's request: agy did not use the login Orb gave it " ++
      "(it can pick up this computer's own Google sign-in). This is not a problem with the Google account; update Orb and retry.")
  else match coreCodes.find? (fun c => lower.contains c) with
    | some code => some s!"Orb Core refused this Antigravity request ({code}). This is not a problem with the Google account; retry, and check the account's VPN route in Inference if it persists."
    | none => none

/-- Google refuses the account until its owner completes a verification in a browser
    (`Eligibility check failed: Your current account is not eligible for Antigravity. Verify your
    account to continue.`). Also matches the published diagnostic, which is what Core sees after
    the transcript decoder. -/
def isAntigravityVerificationError (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  (antigravityOrbRefusal? diagnostic).isNone &&
  (lower.contains "not eligible for antigravity" || lower.contains "eligibility check failed" ||
   lower.contains "verify this antigravity account")

/-- Google has disabled the account for its terms of service. agy's `result` event says only
    `This service has been disabled in this account for violation of Terms of Service` (no 403
    marker; 1 Dec 2026, node turn on dev). Also matches the published diagnostic, which is what
    Core sees after the transcript decoder. -/
def isAntigravityTosBan (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  let denied := lower.contains "permission_denied" || lower.contains "403 forbidden" ||
    lower.contains "http 403" || lower.contains "status code 403"
  (antigravityOrbRefusal? diagnostic).isNone &&
  (lower.contains "tos_violation" || lower.contains "violation of terms of service" ||
   lower.contains "cited its terms of service" ||
   (denied && ["terms of service", "terms acceptance"].any (fun marker => lower.contains marker)))

/-- True when Antigravity failed with a transient Google server capacity / 503 UNAVAILABLE
    error (e.g. `UNAVAILABLE (code 503): No capacity available for model ... on the server`,
    `experiencing high traffic`, `503 Service Unavailable`, `504 DEADLINE_EXCEEDED`). -/
def isAntigravityCapacityError (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  (antigravityOrbRefusal? diagnostic).isNone &&
  (lower.contains "no capacity available" ||
   lower.contains "experiencing high traffic" ||
   lower.contains "unavailable (code 503)" ||
   lower.contains "\"error_code\":503" ||
   lower.contains "service unavailable" ||
   lower.contains "deadline_exceeded" ||
   lower.contains "504 gateway")

/-- True when Antigravity rejected the requested model because this account's plan does not have it
    (e.g. `Antigravity Starter Quota` only exposing `Gemini 4 Hydrogen`, rejecting `gemini-4-neon`). -/
def isAntigravityModelUnavailable (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  (antigravityOrbRefusal? diagnostic).isNone &&
  (lower.contains "invalid model selection" ||
   lower.contains "is not recognized as a known model" ||
   lower.contains "plan does not include the selected model")

/-- True when Antigravity failed with a transient upstream network/stream disconnect
    (e.g. `Post "...streamGenerateContent?alt=sse": EOF`, `There was a network issue connecting
    to the server`, `unexpected EOF`, `connection reset by peer`, `broken pipe`, `i/o timeout`). -/
def isAntigravityNetworkError (diagnostic : String) : Bool :=
  let lower := diagnostic.toLower
  (antigravityOrbRefusal? diagnostic).isNone &&
  (lower.contains "network issue connecting to the server" ||
   (lower.contains "request failed:" && lower.contains "\": eof") ||
   lower.contains "unexpected eof" ||
   lower.contains "connection reset by peer" ||
   lower.contains "broken pipe" ||
   lower.contains "tls handshake timeout" ||
   lower.contains "i/o timeout" ||
   lower.contains "http2: client connection lost")

/-- Publish a stable account diagnostic without echoing Google account identifiers or OAuth URLs. -/
def antigravityAccountError? (diagnostic : String) : Option String :=
  let lower := diagnostic.toLower
  let denied := lower.contains "permission_denied" || lower.contains "403 forbidden" ||
    lower.contains "http 403" || lower.contains "status code 403"
  if let some refusal := antigravityOrbRefusal? diagnostic then some refusal
  else if isAntigravityTosBan diagnostic then
    some "Google denied this Antigravity request and cited its terms of service. Review the account status with Google."
  else if denied then
    some "Google denied this Antigravity request. Check the account’s access to the selected model."
  else if isAntigravityVerificationError diagnostic then
    some "Google asks the owner to verify this Antigravity account before it can be used. Sign in to the account in a browser, complete Google's verification, then retry."
  else if ["authentication timed out", "authentication failed or timed out"].any
      (fun marker => diagnostic.contains marker) then
    some "[orb:provider_unavailable] Antigravity sign-in timed out while contacting Google (a VPN-routed account needs the node to reach the Core relay). Check its connection in Inference if retries keep failing."
  else if lower.contains "oauth2: token expired" then
    some "[orb:token_expired] Antigravity session access token expired while this turn was running; renewing from Orb Core or retry to continue."
  else if ["Authentication required. Please visit", "Waiting for authentication (timeout",
      "paste the authorization code here",
      "accounts.google.com/o/oauth2/auth"].any (fun marker => diagnostic.contains marker) then
    some "Antigravity needs a native Google sign-in for the account on this machine, or the machine could not reach Google to use it (a VPN-routed account needs the node to reach the Core relay). Check its connection in Inference before retrying."
  else if isAntigravityQuotaError diagnostic then
    match extractAntigravityResetToken? diagnostic with
    | some tok => some s!"Antigravity account quota reached (429 RESOURCE_EXHAUSTED, resets in {tok})."
    | none => some "Antigravity account quota reached (429 RESOURCE_EXHAUSTED)."
  else if isAntigravityCapacityError diagnostic then
    some "[orb:provider_unavailable] Google Antigravity servers are temporarily overloaded (503 UNAVAILABLE: no capacity available). Please retry in a moment."
  else if isAntigravityModelUnavailable diagnostic then
    some "This Antigravity account's plan does not include the selected model. Retry to rotate to another account, or pick an available model."
  else if isAntigravityNetworkError diagnostic then
    some "[orb:provider_unavailable] Antigravity lost its connection to Google mid-stream (transient network EOF). Please retry in a moment."
  else none

/-- The native holder and the transcript decoder share this closed diagnostic vocabulary. -/
def antigravityNativeError? : String → Option String
  | "native_turn_timeout" => some "The native Antigravity turn reached its time limit."
  | "native_shared_workspace_denied" => some "Orb could no longer verify the native account and workspace for this turn."
  | "native_holder_protocol" => some "The native Antigravity connection returned an invalid response."
  | "native_holder_unavailable" => some "Orb could not start the native Antigravity runner."
  | "native_turn_already_claimed" => some "This native Antigravity job has already started."
  | _ => none

private def antigravityFailure (event : JVal) (diagnostic : JVal) : String := Id.run do
  if let some message := event.fieldStr? "code" >>= antigravityNativeError? then return message
  if let .str text := diagnostic then
    if ["Native turn unavailable", "Native profile or bound workspace unavailable",
        "A tool permission was declined and Antigravity ended the turn without an assistant response.",
        "Antigravity ended the turn without an assistant response."].contains text then return text
  return (antigravityAccountError? (renderCompact diagnostic)).getD "Antigravity turn failed"

/-- A terminal length stop can spend its final token on reasoning after running tools. -/
def piOutputLimitError : String :=
  s!"{Orb.ErrorCode.tag "pi_output_limit"} Pi reached the model's token limit before producing a reply. Continue with less context or a smaller tool result."

/-- Read only the final message in this Pi run. Earlier tool results and reasoning
    are not assistant text. A run that Pi will retry has no terminal outcome yet. -/
def parsePiAgentEnd (event : JVal) : OneShotLineParsed := Id.run do
  if event.fieldBool? "willRetry" == some true then return {}
  let some last := ((event.fieldArr? "messages").getD #[]).back? | return {}
  let reason := (last.fieldStr? "stopReason").getD "stop"
  let assistant := last.fieldStr? "role" == some "assistant"
  let blocks := (last.fieldArr? "content").getD #[]
  let text := if assistant then String.join ((blocks.filterMap fun block =>
    if block.fieldStr? "type" == some "text" then block.fieldStr? "text" else none).toList) else ""
  let error? :=
    if reason == "error" || reason == "aborted" then
      some (((last.fieldStr? "errorMessage").getD s!"Pi agent stopped with reason: {reason}").take 1000 |>.toString)
    else if assistant && reason == "length" && text.trimAscii.toString.isEmpty then some piOutputLimitError
    else none
  let usage := last.fieldOrNull "usage"
  return {
    textDelta := text
    finalTextFallback := true
    model? := (last.fieldStr? "model").filter (!·.trimAscii.toString.isEmpty)
    inputTokens? := usage.fieldUInt64? "input"
    outputTokens? := usage.fieldUInt64? "output"
    cacheReadTokens? := usage.fieldUInt64? "cacheRead"
    errorMsg? := error?
  }

/-- Parse one Pi `--mode rpc` / `--mode json` event line into `OneShotLineParsed`.
    Strictly separates `thinking_delta` from `text_delta`, correlates `toolCallId` on
    `tool_execution_start`/`tool_execution_end`, and surfaces RPC/agent errors fail-closed. -/
def parsePiRpcEvent (rawLine : String) : OneShotLineParsed := Id.run do
  let trimmed := rawLine.trimAscii.toString
  if trimmed.isEmpty then return {}
  let .ok jv := OrbBin.Json.parse trimmed | return {}
  let ty := (jv.fieldStr? "type").getD ""
  if ty == "compaction_end" || ty == "auto_compaction_end" then
    let result := jv.fieldOrNull "result"
    let text := (result.fieldStr? "summary").getD ""
    let status := if jv.fieldBool? "aborted" == some true || (jv.fieldStr? "errorMessage").isSome then "failed" else "completed"
    let id := (result.fieldStr? "firstKeptEntryId").getD ""
    return compactionActivity s!"pi-{id}-{hash rawLine}" status text
  if ty == "pi_session" then
    let sid? :=
      (jv.fieldStr? "sessionFile").filter (!·.trimAscii.toString.isEmpty)
        |>.orElse (fun _ => (jv.fieldStr? "sessionId").filter (!·.trimAscii.toString.isEmpty))
    let mdl? := (jv.fieldStr? "model").filter (!·.trimAscii.toString.isEmpty)
    return { sessionId? := sid?, model? := mdl? }
  if ty == "message_update" then
    let ame := jv.fieldOrNull "assistantMessageEvent"
    let ameTy := (ame.fieldStr? "type").getD ""
    if ameTy == "thinking_delta" then
      let th := (ame.fieldStr? "delta").getD ""
      return { thinking? := if th.isEmpty then none else some th, thinkingChunk := true }
    else if ameTy == "text_delta" then
      return { textDelta := (ame.fieldStr? "delta").getD "", isChunk := true }
    else if ameTy == "error" then
      let reason := (ame.fieldStr? "reason").orElse (fun _ => ame.fieldStr? "error") |>.getD "Pi stream error"
      return { errorMsg? := some ((reason.take 1000).toString) }
    else if ameTy == "done" then
      let msg := jv.fieldOrNull "message"
      let usage := msg.fieldOrNull "usage"
      return {
        model? := (msg.fieldStr? "model").filter (!·.trimAscii.toString.isEmpty)
        inputTokens? := usage.fieldUInt64? "input"
        outputTokens? := usage.fieldUInt64? "output"
        cacheReadTokens? := usage.fieldUInt64? "cacheRead"
      }
    else return {}
  if ty == "tool_execution_start" then
    let aid := (jv.fieldStr? "toolCallId").filter (!·.isEmpty) |>.getD "pi-tool"
    let toolName := (jv.fieldStr? "toolName").getD "tool"
    let argsVal := jv.fieldOrNull "args"
    let args? := if argsVal.isNull then none else some argsVal
    let detail? :=
      (argsVal.fieldStr? "command")
        |>.orElse (fun _ => argsVal.fieldStr? "path")
        |>.orElse (fun _ => argsVal.fieldStr? "file")
        |>.orElse (fun _ => argsVal.fieldStr? "pattern")
        |>.orElse (fun _ => argsVal.fieldStr? "query")
        |>.map (fun s => (s.take 240).toString)
    let kind :=
      if toolName == "bash" then "command"
      else if toolName == "read" || toolName == "grep" || toolName == "find" || toolName == "ls" then "read"
      else if toolName == "edit" || toolName == "write" then "edit"
      else "tool"
    return { activity? := some {
      id := aid
      label := toolName
      done := false
      failed := false
      kind := kind
      toolUseId? := some aid
      detail? := detail?
      args? := args?
      status := "running"
    } }
  if ty == "tool_execution_end" then
    let aid := (jv.fieldStr? "toolCallId").filter (!·.isEmpty) |>.getD "pi-tool"
    let toolName := (jv.fieldStr? "toolName").getD "tool"
    let isErr := (jv.fieldBool? "isError").getD false
    let resObj := jv.fieldOrNull "result"
    let resTxt : String :=
      match resObj.fieldArr? "content" with
      | some items =>
        let parts : Array String := items.filterMap (·.fieldStr? "text")
        if parts.isEmpty then renderCompact resObj else String.intercalate "\n" parts.toList
      | none =>
        match resObj with
        | .str s => s
        | .null => ""
        | other => renderCompact other
    let bounded : String := if resTxt.length ≤ 4096 then resTxt else (resTxt.take 4096).toString ++ "…"
    let kind :=
      if toolName == "bash" then "command"
      else if toolName == "read" || toolName == "grep" || toolName == "find" || toolName == "ls" then "read"
      else if toolName == "edit" || toolName == "write" then "edit"
      else "tool"
    return { activity? := some {
      id := aid
      label := toolName
      done := true
      failed := isErr
      kind := kind
      toolUseId? := some aid
      result? := if bounded.isEmpty then none else some bounded
      error? := if isErr && !bounded.isEmpty then some ((bounded.take 500).toString) else none
      status := if isErr then "failed" else "completed"
    } }
  if ty == "response" then
    let ok := (jv.fieldBool? "success").getD true
    if !ok then
      let err := (jv.fieldStr? "error").getD "Pi RPC command failed"
      return { errorMsg? := some ((err.take 1000).toString) }
    else return {}
  if ty == "extension_error" || ty == "error" then
    let errObj := jv.fieldOrNull "error"
    let rawMsg :=
      (errObj.fieldStr? "message")
        |>.orElse (fun _ => jv.fieldStr? "error")
        |>.orElse (fun _ => jv.fieldStr? "message")
        |>.getD "Pi harness error"
    return { errorMsg? := some ((rawMsg.take 1000).toString) }
  if ty == "agent_end" then return parsePiAgentEnd jv
  return {}

/-- agy emits conversation snapshots. Other adapters deliver additive events. -/
def accumulateUsageCounter (harness : String) (prior sample : Option UInt64) : Option UInt64 :=
  match prior, sample with
  | some a, some b => some (if harness == "antigravity" || harness == "agy" then max a b else a + b)
  | _, _ => sample.orElse fun _ => prior

/-- Extract session ID, assistant text, tool activities, thinking, and structured JSON errors from a single stdout line. -/
def parseOneShotHarnessEvent (harness : String) (rawLine : String) : OneShotLineParsed := Id.run do
  let trimmed := rawLine.trimAscii.toString
  if trimmed.isEmpty then return {}
  if harness == "pi" then
    return parsePiRpcEvent trimmed
  if harness == "antigravity" then
    let .ok event := OrbBin.Json.parse trimmed | return { errorMsg? := antigravityAccountError? trimmed }
    match event.fieldStr? "event" with
    | some "error" =>
      return { errorMsg? := some (antigravityFailure event (event.fieldOrNull "message")) }
    | some "init" =>
      return { sessionId? := event.fieldStr? "conversation_id" >>= parseUuidCanonical? }
    | some "step_update" =>
      let step := event.fieldOrNull "step_update"
      if step.fieldStr? "step_type" == some "agent_response" then
        let msgId? := (step.fieldNat? "step_index").map fun idx => s!"agy-step-{idx}"
        return { textDelta := (step.fieldStr? "text_delta").getD "", isChunk := msgId?.isSome, messageId? := msgId? }
      if let some tool := step.fieldStr? "tool_name" then
        let some index := step.fieldNat? "step_index" | return {}
        let state := (step.fieldStr? "state").getD ""
        let failed := state == "ERROR" || state == "FAILED"
        let done_ := failed || state == "DONE"
        let toolInfo := step.fieldOrNull "tool_info"
        let rawParams? := (toolInfo.field? "parameters").filter (!·.isNull)
        let args? := rawParams?.map fun v =>
          let s := renderCompact v
          if s.length ≤ 4096 then v else .str ((s.take 4096).toString ++ "…")
        let detail? : Option String :=
          rawParams?.bind fun p =>
            ["CommandLine", "command", "Path", "path", "AbsolutePath", "ToolName", "toolSummary", "Query", "query", "SearchPath"]
              |>.findSome? (fun k => (p.fieldStr? k).filter (!·.trimAscii.toString.isEmpty))
              |>.map (fun s => ((s.trimAscii.toString.take 240).toString))
        let rawOut? :=
          ((toolInfo.fieldStr? "output").orElse (fun _ => toolInfo.fieldStr? "error"))
            |>.filter (!·.isEmpty)
            |>.map (fun s => if s.length ≤ 4096 then s else (s.take 4096).toString ++ "…")
        return { activity? := some {
          id := s!"agy-{(step.fieldStr? "conversation_id").getD ""}-{index}", label := tool, kind := "tool",
          detail? := detail?, error? := if failed then rawOut? else none,
          args? := args?, result? := if done_ then rawOut? else none,
          done := done_, failed, status := if failed then "failed" else if done_ then "completed" else "running" } }
      return {}
    | some "result" =>
      let result := event.fieldOrNull "result"
      let ok := result.fieldStr? "status" == some "SUCCESS"
      let usage := result.fieldOrNull "usage"
      let error := result.fieldOrNull "error"
      return {
        sessionId? := result.fieldStr? "conversation_id" >>= parseUuidCanonical?
        textDelta := if ok then (result.fieldStr? "response").getD "" else ""
        finalTextFallback := true
        errorMsg? := if ok then none else some (antigravityFailure result error)
        inputTokens? := usage.fieldUInt64? "input_tokens", outputTokens? := usage.fieldUInt64? "output_tokens",
        cacheReadTokens? := usage.fieldUInt64? "cache_read_tokens" }
    | _ => return {}
  if harness == "codex" || harness == "opencode" || harness == "grok" then
    let .ok jv := OrbBin.Json.parse trimmed
      | return {}
    let part := jv.fieldOrNull "part"
    let sid? :=
      (jv.fieldStr? "thread_id")
        |>.orElse (fun _ => jv.fieldStr? "sessionID")
        |>.orElse (fun _ => jv.fieldStr? "session_id")
        |>.orElse (fun _ => part.fieldStr? "sessionID")
    let ty := (jv.fieldStr? "type").getD ""
    if harness == "opencode" && (jv.fieldStr? "method") == some "session/update" then
      return parseOpenCodeAcpUpdate ((jv.fieldOrNull "params").fieldOrNull "update")
    if harness == "opencode" && ty == "orb_compaction_pause" then
      return { errorMsg? := some OrbBin.OpenCodeCompaction.pauseMessage }
    if ty == "acp_session" then
      return { sessionId? := (jv.fieldStr? "sessionId").filter (!·.isEmpty) }
    if ty == "error" || ty == "turn.failed" then
      let errObj := jv.fieldOrNull "error"
      let errData := errObj.fieldOrNull "data"
      let rawMsg :=
        (errData.fieldStr? "message")
          |>.orElse (fun _ => errObj.fieldStr? "message")
          |>.orElse (fun _ => jv.fieldStr? "error")
          |>.orElse (fun _ => jv.fieldStr? "message")
          |>.getD "Harness reported a protocol error"
      return { sessionId? := sid?, errorMsg? := some ((rawMsg.take 1000).toString) }
    else if ty == "item.completed" || ty == "item.started" then
      let item := jv.fieldOrNull "item"
      let itemTy := (item.fieldStr? "type").getD ""
      if ty == "item.completed" && itemTy == "agent_message" then
        return {
          sessionId? := sid?
          textDelta := (item.fieldStr? "text").getD ""
          wholeMessage := harness == "codex"
          messageId? := item.fieldStr? "id"
        }
      else if itemTy == "command_execution" then
        let aid := (item.fieldStr? "id").getD "cmd"
        let cmdStr := (item.fieldStr? "command").getD "command"
        let stStr := (item.fieldStr? "status").getD (if ty == "item.completed" then "completed" else "running")
        let isDone := ty == "item.completed" || stStr == "completed" || stStr == "failed"
        let exitCode := (item.fieldInt? "exit_code").getD 0
        let isFailed := stStr == "failed" || (isDone && exitCode != 0)
        return {
          sessionId? := sid?
          activity? := some {
            id := aid
            label := "Bash"
            done := isDone
            failed := isFailed
            kind := "command"
            toolUseId? := some aid
            detail? := some ((cmdStr.take 240).toString)
            status := if isFailed then "failed" else if isDone then "completed" else "running"
          }
        }
      else
        return { sessionId? := sid? }
    else if ty == "tool_use" then
      let toolName := (part.fieldStr? "tool").orElse (fun _ => jv.fieldStr? "name") |>.getD "tool"
      let stateObj := part.fieldOrNull "state"
      let stStr := (stateObj.fieldStr? "status").getD "completed"
      let isDone := stStr == "completed" || stStr == "error" || stStr == "failed" || stStr == "cancelled"
      let isFailed := stStr == "error" || stStr == "failed"
      let aid :=
        (part.fieldStr? "id")
          |>.orElse (fun _ => part.fieldStr? "callID")
          |>.orElse (fun _ => part.fieldStr? "partID")
          |>.orElse (fun _ => jv.fieldStr? "id")
          |>.getD s!"tool-{toolName}"
      let inputObj := stateObj.fieldOrNull "input"
      let detailRaw? :=
        (inputObj.fieldStr? "command")
          |>.orElse (fun _ => inputObj.fieldStr? "filePath")
          |>.orElse (fun _ => inputObj.fieldStr? "path")
          |>.orElse (fun _ => inputObj.fieldStr? "pattern")
          |>.orElse (fun _ => inputObj.fieldStr? "url")
          |>.orElse (fun _ => (stateObj.fieldStr? "title").filter (· != toolName))
      let kind :=
        if toolName == "shell" || toolName == "bash" then "command"
        else if toolName == "read" || toolName == "glob" || toolName == "grep" then "read"
        else if toolName == "edit" || toolName == "write" || toolName == "multiedit" then "edit"
        else "tool"
      let timeObj := stateObj.fieldOrNull "time"
      let startTs := (timeObj.fieldUInt64? "start").orElse (fun _ => jv.fieldUInt64? "timestamp") |>.getD 0
      let endTs? := timeObj.fieldUInt64? "end"
      return {
        sessionId? := sid?
        activity? := some {
          id := aid
          label := toolName
          done := isDone
          failed := isFailed
          kind := kind
          toolUseId? := some aid
          detail? := detailRaw?.map (fun d => (d.take 240).toString)
          error? := if isFailed then toolErrorText? (stateObj.fieldStr? "error") .null else none
          status := if isFailed then "failed" else if isDone then "completed" else "running"
          startedAt := startTs
          updatedAt := endTs?.getD startTs
          finishedAt? := if isDone then endTs? else none
        }
      }
    else if ty == "reasoning" then
      let rText := (part.fieldStr? "text").orElse (fun _ => jv.fieldStr? "text") |>.getD ""
      return { sessionId? := sid?, thinking? := if rText.isEmpty then none else some rText }
    else if ty == "text" then
      let rawTxt := (part.fieldStr? "text").orElse (fun _ => jv.fieldStr? "text") |>.getD ""
      let cleanTxt := if harness == "opencode" && isOpenCodeCompactionSummary rawTxt then "" else rawTxt
      return { sessionId? := sid?, textDelta := cleanTxt }
    else if ty == "assistant" || ty == "message" then
      return { sessionId? := sid?, textDelta := (jv.fieldStr? "content").orElse (fun _ => jv.fieldStr? "text") |>.getD "" }
    else
      let usageObj :=
        match jv.field? "usage" with
        | some u@(.obj _) => u
        | _ =>
          match part.field? "tokens" with
          | some t@(.obj _) => t
          | _ => part.fieldOrNull "usage"
      let inTok? :=
        (usageObj.fieldUInt64? "input_tokens")
          |>.orElse (fun _ => usageObj.fieldUInt64? "input")
          |>.orElse (fun _ => usageObj.fieldUInt64? "prompt_tokens")
      let outTok? :=
        (usageObj.fieldUInt64? "output_tokens")
          |>.orElse (fun _ => usageObj.fieldUInt64? "output")
          |>.orElse (fun _ => usageObj.fieldUInt64? "completion_tokens")
      -- Codex's JSONL turn.completed and Responses usage include cached
      -- tokens in the prompt count. Separate them once, before accumulation.
      -- A standalone cache_read_tokens field instead names an additive bucket.
      let included? :=
        (usageObj.fieldUInt64? "cached_input_tokens")
          |>.orElse (fun _ => (usageObj.fieldOrNull "input_tokens_details").fieldUInt64? "cached_tokens")
          |>.orElse (fun _ => (usageObj.fieldOrNull "prompt_tokens_details").fieldUInt64? "cached_tokens")
      let crTok? :=
        (usageObj.fieldUInt64? "cache_read_input_tokens")
          |>.orElse (fun _ => usageObj.fieldUInt64? "cache_read_tokens")
          |>.orElse (fun _ => usageObj.fieldUInt64? "cached_input_tokens")
          |>.orElse (fun _ => (usageObj.fieldOrNull "cache").fieldUInt64? "read")
          |>.orElse (fun _ => included?)
      let (inTok?, crTok?) := match harness, inTok?, included? with
        | "codex", some total, some cached =>
          let read := min total cached
          (some (total - read), some read)
        | _, _, _ => (inTok?, crTok?)
      let mdl? :=
        (jv.fieldStr? "model")
          |>.orElse (fun _ => part.fieldStr? "model")
          |>.filter (!·.trimAscii.toString.isEmpty)
      return {
        sessionId? := sid?
        model? := mdl?
        inputTokens? := inTok?
        outputTokens? := outTok?
        cacheReadTokens? := crTok?
      }
  else
    return { textDelta := rawLine ++ "\n" }

/-! ### OpenCode over ACP

`opencode run --format json` prints a text part only once it is finished, so a reply
appears all at once. `opencode acp` (Agent Client Protocol, JSON-RPC over stdio) streams
`agent_message_chunk` / `agent_thought_chunk` / `tool_call` updates as they happen.
Pure `/goal` parsing, prompt framing, completion-marker detection, and round decisions live in
`OrbBin.AcpGoal` and are proved in `OrbBin.Spec`. -/

/-- One OpenCode turn (or Goal continuation loop) driven over ACP. -/
structure OpenCodeAcpTurn where
  cwd            : String
  prompt         : String
  model?         : Option String := none
  effort?        : Option String := none
  sessionId?     : Option String := none
  plan           : Bool := false
  goalObjective? : Option String := none
  maxGoalRounds  : Nat := 20
  deriving Repr, Inhabited

private def acpFrame (fields : Array (String × JVal)) : ByteArray :=
  (renderCompact (.obj (#[("jsonrpc", .str "2.0")] ++ fields)) ++ "\n").toUTF8

private def acpRequest (id : Nat) (method : String) (params : JVal) : ByteArray :=
  acpFrame #[("id", .nat id), ("method", .str method), ("params", params)]

/-- Answer an agent-to-client request: permission prompts pick the first allow option
    (Orb runs OpenCode with `OPENCODE_PERMISSION` allow-all, so these are rare); anything
    else is refused, since no client file-system or terminal capability is advertised. -/
def acpClientReply (req : JVal) : ByteArray :=
  let rid := (req.field? "id").getD .null
  if (req.fieldStr? "method") == some "session/request_permission" then
    let opts := ((req.fieldOrNull "params").fieldArr? "options").getD #[]
    let allow? := (opts.find? (fun o => (o.fieldStr? "kind") == some "allow_always")).orElse
      (fun _ => opts.find? (fun o => (o.fieldStr? "kind") == some "allow_once"))
    match allow?.bind (·.fieldStr? "optionId") with
    | some oid => acpFrame #[("id", rid), ("result", .obj #[("outcome",
        .obj #[("outcome", .str "selected"), ("optionId", .str oid)])])]
    | none => acpFrame #[("id", rid), ("result", .obj #[("outcome", .obj #[("outcome", .str "cancelled")])])]
  else
    acpFrame #[("id", rid), ("error", .obj #[("code", .int (-32601)), ("message", .str "method not supported")])]

/-- Pick the agent's own name for `requested` among the `model` options it advertises:
    the exact value, else the same model under another provider prefix
    (`opencode/builtin/smart` → `orbrouter/builtin/smart`). No options: keep `requested`. -/
def resolveAcpModel (requested : String) (options : Array String) : Option String :=
  let tail := fun (s : String) => match s.splitOn "/" with
    | _ :: rest@(_ :: _) => "/".intercalate rest
    | _ => s
  if options.isEmpty || options.contains requested then some requested
  else options.find? (fun o => tail o == tail requested || tail o == requested || o == tail requested)

/-- `model` option values from a `session/new` / `session/resume` result. -/
def acpModelOptions (result : JVal) : Array String :=
  match ((result.fieldArr? "configOptions").getD #[]).find? (fun o => (o.fieldStr? "id") == some "model") with
  | some o => ((o.fieldArr? "options").getD #[]).filterMap (·.fieldStr? "value")
  | none => #[]

/-- Config changes applied after the session exists, in order: model, effort, plan mode. -/
def acpConfigSteps (turn : OpenCodeAcpTurn) : List (String × String) :=
  (turn.model?.filter (!·.isEmpty) |>.map (("model", ·)) |>.toList) ++
  (turn.effort?.filter (!·.isEmpty) |>.map (("effort", ·)) |>.toList) ++
  (if turn.plan then [("mode", "plan")] else [])

/-- Extract `(childSessionId, status)` from an OpenCode ACP child-session status notification
    (`_opencode/session/child_update` or `opencode/session/child_update`). -/
def parseOpenCodeAcpChildStatus? (m : JVal) : Option (String × String) := do
  let method ← m.fieldStr? "method"
  if method != "_opencode/session/child_update" && method != "opencode/session/child_update" then none
  let params := m.fieldOrNull "params"
  if (params.fieldStr? "type").getD "" != "status" then none
  let childId ← (params.fieldStr? "childSessionId").filter (!·.isEmpty)
  let status ← (params.fieldStr? "status").filter (!·.isEmpty)
  return (childId, status)

/-- Update the set of live OpenCode background child subagent sessions from a child status event. -/
def updateOpenCodeAcpChildren (openChildren : Array String) (childId status : String) : Array String :=
  if status == "completed" || status == "interrupted" || status == "failed" then
    openChildren.filter (· != childId)
  else if status == "created" || status == "running" then
    if openChildren.contains childId then openChildren else openChildren.push childId
  else
    openChildren

/-- Extract the OpenCode background shell ID (`sh_...`) when a `shell` tool_call_update moves a
    command to the background (`Command moved to the background (shell ID: sh_...)`). -/
def extractOpenCodeBgShellId? (u : JVal) : Option String :=
  let kind := (u.fieldStr? "sessionUpdate").getD ""
  if kind != "tool_call_update" && kind != "tool_call" then none
  else
    let marker := "Command moved to the background (shell ID: "
    let extractFrom := fun (txt : String) =>
      match txt.splitOn marker with
      | _ :: rest :: _ =>
        let raw := ((rest.splitOn ")").headD "").trimAscii.toString
        if raw.startsWith "sh_" then some raw else none
      | _ => none
    let rawOut := u.fieldOrNull "rawOutput"
    (rawOut.fieldStr? "shellID" |>.filter (·.startsWith "sh_"))
      |>.orElse (fun _ => (rawOut.fieldStr? "output").bind extractFrom)
      |>.orElse (fun _ =>
        match u.field? "content" with
        | some (.arr items) =>
          items.findSome? fun it =>
            let txt := (it.fieldStr? "text").getD ((it.fieldOrNull "content").fieldStr? "text" |>.getD "")
            extractFrom txt
        | _ => none)

private def acpBgChildrenResumePrompt : String :=
  "All background subagents have finished and delivered their results to your session inbox. Incorporate their results and complete the user's request."

private def acpBgShellsNoticePrompt (shells : Array String) : String :=
  let list := String.intercalate ", " shells.toList
  s!"Background shell(s) ({list}) are still running. Ending this turn closes the OpenCode ACP process and cancels background shell notifications. Wait for them to finish before completing your response (or summarize and stop if you intentionally want to leave them)."

/-- Run one turn of `bin acp` in `turn.cwd`. Every `session/update` line is passed to `onLine`
    unchanged; the session id is reported as `{"type":"acp_session","sessionId":…}` and a
    failed request as `{"type":"error",…}`, so `parseOneShotHarnessEvent "opencode"` reads
    all of it. Returns the process exit code (non-zero when the turn failed). -/
private def spawnAcp (bin : String) (env : Array String) (turn : OpenCodeAcpTurn) : IO SpawnedPgrp := do
  let shArgs := #["-c", "cd \"$1\" && shift && exec \"$@\"", "sh", turn.cwd, bin, "acp"]
  spawnPgrp "/bin/sh" shArgs env (pipeStdin := true) (nullStdio := true) (pipeStdout := true)

private def driveOpenCodeAcpTurn (sp : HarnessProcessGroup) (env : Array String) (receipt : System.FilePath) (turn : OpenCodeAcpTurn)
    (onLine : String → IO Unit) (onSpawn : Int64 → IO Unit) : IO UInt32 := do
  onSpawn sp.pid
  let send := fun (b : ByteArray) => do discard <| writeFdAll sp.stdinFd b
  let cwdJ := JVal.str turn.cwd
  let resumeSid? := turn.sessionId?.filter (fun s => s.startsWith "ses_")
  let newSession := acpRequest 2 "session/new" (.obj #[("cwd", cwdJ), ("mcpServers", .arr #[])])
  let initialPrompt := match turn.goalObjective? with
    | some obj => formatAcpGoalPrompt obj 0
    | none => turn.prompt
  let mut sid := ""
  let mut steps := acpConfigSteps turn
  let mut failed := false
  let mut finished := false
  let mut resuming := resumeSid?.isSome
  let mut activePromptId : Nat := 3
  let mut goalRound : Nat := 0
  let mut roundText := ""
  let mut roundHadActivity := false
  let mut openChildren : Array String := #[]
  let mut bgShells : Array String := #[]
  let mut waitingChildren := false
  let mut bgFollowupRounds : Nat := 0
  let mut buf := ByteArray.empty
  let mut legacySummaries := OrbBin.OpenCodeCompaction.LegacyReader.init env
  let initCaps : JVal := .obj #[("session", .obj #[("compaction", .obj #[])]), ("_meta", .obj #[("opencode/child-session-updates", .bool true)])]
  send (acpRequest 1 "initialize" (.obj #[("protocolVersion", .nat 1), ("clientCapabilities", initCaps)]))
  let isStopping := do
    sp.lock.atomically do
      match ← sp.state.get with
      | .running => return false
      | _ => return true
  let nextBgPromptId := fun (cur : Nat) => if cur < 200 then 200 else cur + 1
  let report := fun (msg : String) =>
    onLine (renderCompact (.obj #[("type", .str "error"), ("error", .obj #[("message", .str ((msg.take 1000).toString))])]))
  while !finished do
    let chunk ← match ← (readFdChunk sp.stdoutFd 16384).toBaseIO with
      | .ok c => pure c
      | .error _ => pure ByteArray.empty
    if chunk.isEmpty then
      if !finished then
        let stopping ← isStopping
        if !stopping then
          failed := true
          report (if ← OrbBin.OpenCodeCompaction.hasPauseReceipt receipt sid then OrbBin.OpenCodeCompaction.pauseMessage
            else "OpenCode ACP process ended before the turn finished")
      break
    let (lines, rem) := drainNewlineByteLines (buf ++ chunk)
    buf := rem
    for ln in lines do
      let .ok m := OrbBin.Json.parse ln.trimAscii.toString | continue
      let method? := m.fieldStr? "method"
      let id? := (m.field? "id").bind (fun v => match v with | .num r => r.toNat? | _ => none)
      match method?, id? with
      | some "session/update", _ =>
        let params := m.fieldOrNull "params"
        let rawUpd := params.fieldOrNull "update"
        let (reader, internal) ← legacySummaries.consume ((params.fieldStr? "sessionId").getD sid) rawUpd onLine
        legacySummaries := reader
        if internal then continue
        onLine ln
        if let some shId := extractOpenCodeBgShellId? rawUpd then
          if !bgShells.contains shId then bgShells := bgShells.push shId
        if turn.goalObjective?.isSome then
          let upd := parseOpenCodeAcpUpdate rawUpd
          if !upd.textDelta.isEmpty then roundText := roundText ++ upd.textDelta
          if upd.activity?.isSome then roundHadActivity := true
      | some _, some _ => send (acpClientReply m)
      | some _, none =>
        if let some (childId, childStatus) := parseOpenCodeAcpChildStatus? m then
          openChildren := updateOpenCodeAcpChildren openChildren childId childStatus
          if waitingChildren && openChildren.isEmpty then
            waitingChildren := false
            let stopping ← isStopping
            if stopping || bgFollowupRounds ≥ 16 then
              finished := true
            else
              bgFollowupRounds := bgFollowupRounds + 1
              activePromptId := nextBgPromptId activePromptId
              roundText := ""
              roundHadActivity := false
              send (acpRequest activePromptId "session/prompt" (.obj #[
                ("sessionId", .str sid),
                ("prompt", .arr #[.obj #[("type", .str "text"), ("text", .str acpBgChildrenResumePrompt)]])]))
      | none, some rid =>
        let err? := (m.field? "error").map (fun e => (e.fieldStr? "message").getD (renderCompact e))
        if rid == 1 then
          match err? with
          | some e => failed := true; report s!"OpenCode ACP initialize failed: {e}"; finished := true
          | none =>
            match resumeSid? with
            | some s => send (acpRequest 2 "session/resume" (.obj #[("sessionId", .str s), ("cwd", cwdJ), ("mcpServers", .arr #[])]))
            | none => send newSession
        else if rid == 2 then
          if err?.isSome && resuming then
            -- The stored session is gone (other machine, pruned): start a fresh one.
            resuming := false
            send newSession
          else
            match err? with
            | some e => failed := true; report s!"OpenCode ACP session failed: {e}"; finished := true
            | none =>
              sid := if resuming then (resumeSid?.getD "") else ((m.fieldOrNull "result").fieldStr? "sessionId").getD ""
              onLine (renderCompact (.obj #[("type", .str "acp_session"), ("sessionId", .str sid)]))
              let options := acpModelOptions (m.fieldOrNull "result")
              steps := steps.filterMap fun (cfg, v) =>
                if cfg == "model" then (resolveAcpModel v options).map (cfg, ·) |>.orElse (fun _ => some (cfg, v))
                else some (cfg, v)
              match steps with
              | (cfg, v) :: _ => send (acpRequest 10 "session/set_config_option"
                  (.obj #[("sessionId", .str sid), ("configId", .str cfg), ("value", .str v)]))
              | [] => send (acpRequest activePromptId "session/prompt" (.obj #[("sessionId", .str sid),
                  ("prompt", .arr #[.obj #[("type", .str "text"), ("text", .str initialPrompt)]])]))
        else if rid == 10 then
          if let some e := err? then
            if (steps.head?.map Prod.fst) == some "model" then
              failed := true; report s!"OpenCode rejected model {turn.model?.getD ""}: {e}"; finished := true
          if !finished then
            steps := steps.drop 1
            match steps with
            | (cfg, v) :: _ => send (acpRequest 10 "session/set_config_option"
                (.obj #[("sessionId", .str sid), ("configId", .str cfg), ("value", .str v)]))
            | [] => send (acpRequest activePromptId "session/prompt" (.obj #[("sessionId", .str sid),
                ("prompt", .arr #[.obj #[("type", .str "text"), ("text", .str initialPrompt)]])]))
        else if rid == activePromptId then
          onLine "{}" -- the round is over, so an open thought is too
          if ← OrbBin.OpenCodeCompaction.hasPauseReceipt receipt sid then
            failed := true; report OrbBin.OpenCodeCompaction.pauseMessage; finished := true
          else if let some e := err? then
            failed := true; report e; finished := true
          else
            let stopReason := ((m.fieldOrNull "result").fieldStr? "stopReason").getD ""
            let stopping ← isStopping
            if stopping || stopReason == "cancelled" then
              finished := true
            else if !openChildren.isEmpty && bgFollowupRounds < 16 then
              -- Keep `opencode acp` alive while background subagents run so `cli.acp.turn.background`
              -- finishes them and delivers their results into `session_inbox`.
              waitingChildren := true
            else if !bgShells.isEmpty && bgFollowupRounds < 16 then
              let pendingShells := bgShells
              bgShells := #[]
              bgFollowupRounds := bgFollowupRounds + 1
              activePromptId := nextBgPromptId activePromptId
              roundText := ""
              roundHadActivity := false
              send (acpRequest activePromptId "session/prompt" (.obj #[
                ("sessionId", .str sid),
                ("prompt", .arr #[.obj #[("type", .str "text"), ("text", .str (acpBgShellsNoticePrompt pendingShells))]])]))
            else
              match turn.goalObjective? with
              | none => finished := true
              | some obj =>
                match stepAcpGoalRound obj goalRound turn.maxGoalRounds stopping stopReason roundText roundHadActivity with
                | .finishOk =>
                  finished := true
                | .failClosed reason =>
                  failed := true
                  report reason
                  finished := true
                | .continueNext nextRound nextReqId nextPrompt =>
                  goalRound := nextRound
                  activePromptId := nextReqId
                  roundText := ""
                  roundHadActivity := false
                  send (acpRequest activePromptId "session/prompt" (.obj #[
                    ("sessionId", .str sid),
                    ("prompt", .arr #[.obj #[("type", .str "text"), ("text", .str nextPrompt)]])]))
      | none, none => pure ()
      if finished then break
  discard <| legacySummaries.flush onLine (!failed && !(← isStopping))
  -- The agent stays up for further prompts: closing stdin ends it; after a 3 s grace
  -- period SIGTERM to its process group covers a hang.
  closeFdRaw sp.stdinFd
  let mut exited := false
  for _ in [0:60] do
    if !exited then
      if (← sp.pollExit).isSome then exited := true
      else IO.sleep 50
  if !exited then
    sp.signalRunning 15
    discard <| sp.waitExit
  closeFdRaw sp.stdoutFd
  return if failed then 1 else 0

def runOpenCodeAcpTurn (bin : String) (env : Array String) (turn : OpenCodeAcpTurn)
    (onLine : String → IO Unit) (onSpawn : Int64 → IO Unit := fun _ => pure ())
    : IO UInt32 := IO.FS.withTempFile fun _ receipt => do
  let env := (env.filter (!·.startsWith "ORB_COMPACTION_RECEIPT=")).push s!"ORB_COMPACTION_RECEIPT={receipt}"
  let sp ← spawnAcp bin env turn
  driveOpenCodeAcpTurn (← ownGroup sp) env receipt turn onLine onSpawn

/-- Persisted manifest for a file-spooled one-shot local harness run, allowing a restarted
    `orb-locald` to reattach to a still-running process or recover a completed answer. -/
structure PersistedOneShotRun where
  id          : String
  harness     : String
  cwd         : String
  pid         : Int64
  generation  : UInt64 := 1
  startTicks? : Option UInt64 := none
  bootId?     : Option String := none
  model?      : Option String := none
  sessionId?  : Option String := none
  resumed     : Bool := false
  turnCount   : Nat := 0
  startedAt   : UInt64 := 0
  spoolPath   : String
  exitPath    : String
  receiptRunId? : Option String := none
  deriving Repr, BEq

def PersistedOneShotRun.toJVal (m : PersistedOneShotRun) : JVal :=
  let base : Array (String × JVal) := #[
    ("id", .str m.id),
    ("harness", .str m.harness),
    ("cwd", .str m.cwd),
    ("pid", JVal.int (Int.ofNat m.pid.toNatClampNeg)),
    ("generation", JVal.uint64 m.generation),
    ("resumed", .bool m.resumed),
    ("turn_count", JVal.nat m.turnCount),
    ("started_at", JVal.uint64 m.startedAt),
    ("spool_path", .str m.spoolPath),
    ("exit_path", .str m.exitPath)
  ]
  let base := match m.startTicks? with | some t => base.push ("start_ticks", JVal.uint64 t) | none => base
  let base := match m.bootId? with | some b => base.push ("boot_id", .str b) | none => base
  let base := match m.model? with | some mdl => base.push ("model", .str mdl) | none => base
  let base := match m.sessionId? with | some sid => base.push ("session_id", .str sid) | none => base
  let base := match m.receiptRunId? with | some rid => base.push ("receipt_run_id", .str rid) | none => base
  .obj base

/-- Decode SQLite's positive signed range before any UInt64 narrowing,
    including when restoring a one-shot manifest. -/
def clientRunPair? (jv : JVal) (key : String := "run_id") : Option (String × UInt64) := do
  let rid ← jv.fieldStr? key
  guard (parseUuidCanonical? rid == some rid)
  let gen ← jv.fieldNat? "generation"
  guard (gen > 0 && gen ≤ 0x7fffffffffffffff)
  if let some exact := jv.field? "generation_decimal" then
    guard (exact.asStr? == some (toString gen))
  return (rid, gen.toUInt64)

def PersistedOneShotRun.fromJVal? (jv : JVal) : Option PersistedOneShotRun := do
  let id ← jv.fieldStr? "id"
  let harness ← jv.fieldStr? "harness"
  let cwd ← jv.fieldStr? "cwd"
  let pidInt ← jv.fieldInt? "pid"
  if pidInt <= 0 then none
  let spoolPath ← jv.fieldStr? "spool_path"
  let exitPath ← jv.fieldStr? "exit_path"
  -- Keep supervising the process even if its settlement authority is absent.
  let pair? := clientRunPair? jv "receipt_run_id"
  some {
    id := id
    harness := harness
    cwd := cwd
    pid := Int64.ofInt pidInt
    generation := ((jv.fieldNat? "generation").filter (fun n => n > 0 && n ≤ 0x7fffffffffffffff)).getD 1 |>.toUInt64
    startTicks? := jv.fieldUInt64? "start_ticks"
    bootId? := (jv.fieldStr? "boot_id").filter (!·.trimAscii.toString.isEmpty)
    model? := (jv.fieldStr? "model").filter (!·.trimAscii.toString.isEmpty)
    sessionId? := (jv.fieldStr? "session_id").filter (!·.trimAscii.toString.isEmpty)
    resumed := (jv.fieldBool? "resumed").getD false
    turnCount := (jv.fieldNat? "turn_count").getD 0
    startedAt := (jv.fieldUInt64? "started_at").getD 0
    spoolPath := spoolPath
    exitPath := exitPath
    receiptRunId? := pair?.map Prod.fst
  }

private def writePersistedRunManifest (dir : System.FilePath) (safe : String) (m : PersistedOneShotRun) : IO Unit := do
  let tmp := dir / s!"{safe}.json.tmp"
  let dst := dir / s!"{safe}.json"
  IO.FS.writeFile tmp (renderCompact m.toJVal ++ "\n")
  IO.FS.rename tmp dst

private def readExitCodeFile? (path : System.FilePath) : IO (Option UInt32) := do
  match ← (IO.FS.readFile path).toBaseIO with
  | .error _ => return none
  | .ok raw =>
    match raw.trimAscii.toString.toNat? with
    | some n => return some n.toUInt32
    | none => return none

/-- Clear `sessionId?` on a finished persisted spool manifest for `id` so a fresh `orb-locald`
    restart after an Antigravity account-source switch (`Core accounts` <-> `Local login`) cannot
    reattach and resume the previous home's thread. -/
def clearPersistedRunSessionId (spoolDir? : Option System.FilePath) (id : String) : IO Unit := do
  let (some spoolDir, some safeId) := (spoolDir?, sanitizeSpoolId? id) | return ()
  let dst := spoolDir / s!"{safeId}.json"
  let .ok raw ← (IO.FS.readFile dst).toBaseIO | return ()
  let .ok jv := OrbBin.Json.parse raw | return ()
  let some m := PersistedOneShotRun.fromJVal? jv | return ()
  if m.id != id || m.sessionId?.isNone then return ()
  let exited := (← readExitCodeFile? (System.FilePath.mk m.exitPath)).isSome ||
    !(← isAnchoredProcessAlive m.pid m.startTicks? m.bootId?)
  if exited then
    discard <| (writePersistedRunManifest spoolDir safeId { m with sessionId? := none, resumed := false }).toBaseIO

private def removeSpoolArtifacts (dir : System.FilePath) (safe : String) : IO Unit := do
  for ext in #[".json", ".json.tmp", ".jsonl", ".exit", ".exit.tmp"] do
    discard <| (IO.FS.removeFile (dir / s!"{safe}{ext}")).toBaseIO

/-- Whether a full-text `text_delta` snapshot should be persisted/broadcast now (`80 ms` coalesce window).
    First chunk after idle/tool flushes immediately; rapid token bursts coalesce to ~12.5 Hz so
    high-rate CLIs like `agy` do not flood `mission_events` or `BroadcastHub`. -/
def shouldFlushStructuredDelta (lastEmitMs nowMs : Nat) (minIntervalMs : Nat := 80) : Bool :=
  lastEmitMs == 0 || nowMs ≥ lastEmitMs + minIntervalMs

private structure OneShotStreamTrack where
  lastMsgId?        : Option String := none
  echo              : GoalEchoTracker := {}
  lastDeltaEmitMs   : Nat := 0
  pendingDeltaText? : Option String := none
  /-- The thought being streamed: one event, sent again as it grows. -/
  thought           : String := ""
  thoughtId         : String := ""
  thoughtSentMs     : Nat := 0

/-- Send the streamed thought, at most twice a second while it grows. `done` closes it. -/
private def sendThought
    (mgr : WarmHarnessManager) (id : String)
    (trackRef : IO.Ref OneShotStreamTrack) (emitEvents done : Bool) : IO Unit := do
  let nowMs ← IO.monoMsNow
  let tr ← trackRef.get
  if tr.thoughtId.isEmpty || (!done && (tr.thought.trimAscii.isEmpty || nowMs < tr.thoughtSentMs + 500)) then return
  trackRef.modify fun t =>
    if done then { t with thought := "", thoughtId := "", thoughtSentMs := 0 } else { t with thoughtSentMs := nowMs }
  if emitEvents && !tr.thought.trimAscii.isEmpty then
    let cb ← getCallbacksFor mgr id
    cb.onStructuredEvent "thinking" (.obj #[("content", .str tr.thought), ("thought_id", .str tr.thoughtId),
      ("done", .bool done)])

private def flushPendingStructuredDelta
    (mgr : WarmHarnessManager) (id : String)
    (trackRef : IO.Ref OneShotStreamTrack) (emitEvents : Bool)
    (force : Bool := false) : IO Unit := do
  if !emitEvents then return
  if force then sendThought mgr id trackRef emitEvents true
  let nowMs ← IO.monoMsNow
  let pending? ← trackRef.modifyGet fun tr =>
    match tr.pendingDeltaText? with
    | some txt =>
      if force || shouldFlushStructuredDelta tr.lastDeltaEmitMs nowMs then
        (some txt, { tr with lastDeltaEmitMs := nowMs, pendingDeltaText? := none })
      else
        (none, tr)
    | none => (none, tr)
  if let some txt := pending? then
    let cb ← getCallbacksFor mgr id
    cb.onStructuredEvent "text_delta" (.obj #[("content", .str txt)])

/-- Shared one-shot NDJSON line processor used by both live spawns and restart-reattached tailers. -/
private def makeOneShotLineHandler
    (mgr : WarmHarnessManager)
    (id harness : String)
    (stRef : IO.Ref LocalRunState)
    (trackRef : IO.Ref OneShotStreamTrack)
    (emitEvents : Bool := true) : String → IO Unit := fun ln => do
  let nowSec ← nowEpoch
  stRef.modify fun s => { s with lastProgressEpoch := nowSec }
  let parsed := parseOneShotHarnessEvent harness ln
  if let some sid := parsed.sessionId? then
    stRef.modify fun s => { s with sessionId? := some sid }
  if parsed.model?.isSome || parsed.inputTokens?.isSome || parsed.outputTokens?.isSome || parsed.cacheReadTokens?.isSome then
    stRef.modify fun s => {
      s with
      model? := parsed.model?.orElse (fun _ => s.model?)
      inputTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness s.inputTokens? parsed.inputTokens?
      outputTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness s.outputTokens? parsed.outputTokens?
      cacheReadTokens? := OrbBin.ClaudeControl.accumulateUsageCounter harness s.cacheReadTokens? parsed.cacheReadTokens?
    }
  if let some errMsg := parsed.errorMsg? then
    stRef.modify fun s => { s with error? := some errMsg }
  if parsed.thinkingChunk then
    let fresh := s!"{nowSec}-{← IO.monoNanosNow}"
    trackRef.modify fun tr =>
      { tr with thought := tr.thought ++ parsed.thinking?.getD "", thoughtId := if tr.thoughtId.isEmpty then fresh else tr.thoughtId }
    sendThought mgr id trackRef emitEvents false
  else
    sendThought mgr id trackRef emitEvents true
    if let some th := parsed.thinking? then
      if emitEvents then
        let cb ← getCallbacksFor mgr id
        cb.onStructuredEvent "thinking" (.obj #[("content", .str th), ("done", .bool true)])
  if let some act := parsed.activity? then
    flushPendingStructuredDelta mgr id trackRef emitEvents true
    trackRef.modify fun tr =>
      { tr with echo := if tr.echo.currStep.isEmpty then tr.echo else { tr.echo with toolAfterCurr := true }, lastDeltaEmitMs := 0 }
    let nextActs ← stRef.modifyGet fun s =>
      let updated :=
        if s.activities.any (fun a => a.id == act.id) then
          s.activities.map (fun a => if a.id == act.id then act else a)
        else
          s.activities.push act
      (updated, { s with activities := updated })
    if emitEvents then
      let cb ← getCallbacksFor mgr id
      cb.onStructuredEvent (if act.done then "tool_result" else "tool_call") act.toJVal
      cb.onOutputEvent (.obj #[
        ("text", .str ""),
        ("reset", .bool false),
        ("activities", .arr (nextActs.map LocalActivityItem.toJVal))
      ])
  if !parsed.textDelta.isEmpty then
    let tr ← trackRef.get
    let (priorFull, emittedDelta, fullText, nextLastMsg) ← stRef.modifyGet fun s =>
      let (piece, nextId) := joinHarnessText harness s.text tr.lastMsgId? parsed
      let nextText := s.text ++ piece
      ((s.text, piece, nextText, nextId), { s with text := nextText })
    let nowMs ← IO.monoMsNow
    let emitNow := emitEvents && shouldFlushStructuredDelta tr.lastDeltaEmitMs nowMs
    trackRef.set {
      lastMsgId? := nextLastMsg
      echo := stepGoalEchoTracker tr.echo priorFull parsed emittedDelta
      lastDeltaEmitMs := if emitNow then nowMs else tr.lastDeltaEmitMs
      pendingDeltaText? := if !emitEvents || emitNow then none else some fullText
    }
    if emitEvents then
      let cb ← getCallbacksFor mgr id
      if emitNow then
        cb.onStructuredEvent "text_delta" (.obj #[("content", .str fullText)])
      cb.onOutputEvent (.obj #[("text", .str emittedDelta), ("reset", .bool false)])

/-- Drain all currently available bytes from `spoolHandle`, feeding complete lines to `handleLine`. -/
private def drainSpoolAvailable
    (spoolHandle : IO.FS.Handle)
    (initBuf : ByteArray)
    (handleLine : String → IO Unit) : IO ByteArray := do
  let mut buf := initBuf
  repeat
    match ← (spoolHandle.read 16384).toBaseIO with
    | .error _ => break
    | .ok chunk =>
      if chunk.isEmpty then break
      let (lines, rem) := drainNewlineByteLines (buf ++ chunk)
      buf := rem
      for ln in lines do
        handleLine ln
  return buf

/-- Watchdog policy for spooled `antigravity` CLI runs (`agy 1.5.13` can hang indefinitely after
    emitting a terminal `result` event or after repeated `error_message` 503 retries without
    exiting). Returns `some (exitCode, diagnostic?)` when the process should be reaped. -/
def antigravitySpoolWatchdogDecision
    (harness : String) (seenResult lastWasErrorStep : Bool) (silentMs postResultMs : Nat) :
    Option (UInt32 × Option String) :=
  if harness != "antigravity" then none
  else if seenResult && postResultMs ≥ 15000 then
    some (0, none)
  else if lastWasErrorStep && silentMs ≥ 90000 then
    some (124, some "[orb:provider_unavailable] Google Antigravity servers are temporarily overloaded (503 UNAVAILABLE) and the CLI stopped responding. Please retry.")
  else if silentMs ≥ 900000 then
    some (124, some "[orb:idle_timeout] Antigravity CLI stopped producing output for 15 minutes and was terminated. Please retry.")
  else none

/-- Tail `spoolHandle` until `g` exits (or `exitPath` appears for a reattached run),
    draining all remaining bytes before returning the exit code. For `antigravity` runs,
    applies `antigravitySpoolWatchdogDecision` so a hung `agy` process cannot spin forever. -/
private def tailSpoolUntilExit
    (spoolHandle : IO.FS.Handle)
    (exitPath : System.FilePath)
    (g : HarnessProcessGroup)
    (initBuf : ByteArray)
    (handleLine : String → IO Unit)
    (harness : String := "")
    (onWatchdogError : String → IO Unit := fun _ => pure ())
    (onIdleTick : IO Unit := pure ()) : IO UInt32 := do
  let mut buf := initBuf
  let mut exitCode? : Option UInt32 := none
  let mut lastActivityMs ← IO.monoMsNow
  let mut seenResultAtMs? : Option Nat := none
  let mut lastWasErrorStep := false
  while exitCode?.isNone do
    match ← (spoolHandle.read 16384).toBaseIO with
    | .ok chunk =>
      if !chunk.isEmpty then
        let nowMs ← IO.monoMsNow
        lastActivityMs := nowMs
        let (lines, rem) := drainNewlineByteLines (buf ++ chunk)
        buf := rem
        for ln in lines do
          if ln.contains "\"event\":\"result\"" then
            seenResultAtMs? := some nowMs
            lastWasErrorStep := false
          else if ln.contains "\"step_type\":\"error_message\"" then
            lastWasErrorStep := true
          else if !ln.trimAscii.toString.isEmpty then
            lastWasErrorStep := false
          handleLine ln
      else
        if g.isDirectChild then
          if let some code ← g.pollExit then
            exitCode? := some code
        else
          if let some code ← readExitCodeFile? exitPath then
            exitCode? := some code
          else if !(← isAnchoredProcessAlive g.pid g.startTicks? g.bootId?) then
            -- Re-check exitPath once after observing process death in case it landed right before exit.
            let code ← match ← readExitCodeFile? exitPath with
              | some ec => pure ec
              | none =>
                let st ← g.state.get
                pure (match st with | .stopping | .reaped _ => 143 | .running => 137)
            exitCode? := some code
        if exitCode?.isNone && harness == "antigravity" then
          let nowMs ← IO.monoMsNow
          let silentMs := nowMs - lastActivityMs
          let postResultMs := match seenResultAtMs? with | some t => nowMs - t | none => 0
          if let some (wCode, wErr?) := antigravitySpoolWatchdogDecision harness seenResultAtMs?.isSome lastWasErrorStep silentMs postResultMs then
            if let some msg := wErr? then onWatchdogError msg
            g.claimStop
            g.finishStop
            exitCode? := some wCode
        if exitCode?.isNone then
          onIdleTick
          IO.sleep 30
    | .error _ =>
      exitCode? := some 1
  buf ← drainSpoolAvailable spoolHandle buf handleLine
  if !buf.isEmpty then
    if let some tail := String.fromUTF8? buf then
      if !tail.trimAscii.toString.isEmpty then
        handleLine tail
  onIdleTick
  return exitCode?.getD 1

/-- A new account home cannot resume a thread owned by the previous home. -/
def turnSessionId (fresh : Bool) (requested previous : Option String) : Option String :=
  if fresh then none
  else requested.filter (!·.trimAscii.toString.isEmpty) |>.orElse (fun _ => previous)

/-- Launch a turn for any supported local harness (`claudecode` via warm bidirectional stdio, or one-shot CLI for others).
    Automatically evaluates worktree isolation when requested and captures pre/post-turn git checkpoints! -/
def startHarnessTurn
    (mgr : WarmHarnessManager)
    (id : String)
    (harness : String)
    (binPath : String)
    (requestedCwd : String)
    (prompt : String)
    (generation : UInt64 := 1)
    (model? : Option String := none)
    (effort? : Option String := none)
    (sessionId? : Option String := none)
    (permissionMode : ClaudePermissionMode := .bypassPermissions)
    (worktreeMode : String := "local") -- "local" | "worktree" | "auto"
    (imagePaths : Array String := #[])
    (callbacks : HarnessCallbacks := {})
    (worktreesParentDir? : Option String := none)
    -- Set for turns on Core's provider accounts (Core's own turns, and `orb-locald` turns with
    -- "Core accounts"): proxy environment and CLI arguments from
    -- `OrbBin.HarnessProxy.harnessProxySetup`. The model is then used as given.
    (extraEnv : Array (String × String) := #[])
    (extraArgs : Array String := #[]) (launchAllowed : IO Bool := pure true)
    (receiptRunId? : Option String := none) (freshSession : Bool := false)
    (afterOneShotReap : IO Unit := pure ()) : IO (Except String LocalRunState) := do
  let effort? := resolveModelEffort harness effort?
  let resolvedBin? ←
    if !binPath.trimAscii.toString.isEmpty && (← System.FilePath.pathExists binPath.trimAscii.toString) then
      pure (some binPath.trimAscii.toString)
    else
      let defaultBin :=
        if harness == "claudecode" then "claude"
        else if harness == "antigravity" then "agy"
        else if harness == "vibe" then "vibe-acp"
        else harness
      resolveHarnessBinary? defaultBin none
  let some actualBin := resolvedBin?
    | return .error s!"CLI binary for {harness} is not installed"

  -- Resolve optional git worktree isolation via `Orb.Kernel.worktreeDecisionStep`
  let mut effectiveCwd := requestedCwd.trimAscii.toString
  let mut createdWtPath? : Option String := none
  if worktreeMode == "worktree" || worktreeMode == "auto" then
    let otherCwds ← activeRunCwdsExcept mgr id
    let wtStatus ← inspectWorktreeStatus effectiveCwd id otherCwds (preferWorktree := worktreeMode == "worktree") worktreesParentDir?
    if wtStatus.isGitRepo && wtStatus.createWorktree then
      if let .ok wt ← createMissionWorktree effectiveCwd id none worktreesParentDir? then
        effectiveCwd := wt.worktreePath
        createdWtPath? := some wt.worktreePath

  -- A warm Claude started with `extraEnv` holds that turn's proxy credential, which expires.
  -- Such turns never reuse it, and a later turn on the local login never reuses a proxied one:
  -- retire it and wait for its reader to finish *before* this turn's callbacks and state
  -- exist, so its end-of-stream handling cannot touch this turn.
  if harness == "claudecode" then
    let old? ← mgr.registration.atomically <| mgr.mu.atomically do
      if !(← launchAllowed) then return none
      let ws ← mgr.warmProcsRef.get
      let old? := (ws.find? (fun (k, _) => k == id)).map Prod.snd
        |>.filter (fun o => !extraEnv.isEmpty || o.proxied)
      if let some old := old? then old.aliveRef.set false
      return old?
    if let some old := old? then
      old.aliveRef.set false
      old.signalRunning 15
      let mut waitedMs := 0
      while !(← old.readerExitedRef.get) && waitedMs < 10000 do
        if waitedMs == 3000 then
          old.signalRunning 9
        IO.sleep 50
        waitedMs := waitedMs + 50
      if !(← old.readerExitedRef.get) then return .error "warm_retirement_unconfirmed"

  let prevState? ← getRunState? mgr id
  let prevTurns := (prevState?.map (·.turnCount)).getD 0
  let resumeSid? := turnSessionId freshSession sessionId? (prevState?.bind (·.sessionId?))
  -- `pi -p` never names a session Orb can resume, so a fresh Pi conversation gets a file in its
  -- per-mission agent directory, as node turns do (`sessions/mission.jsonl`; `--session <path>`
  -- creates it). The path is the run's session id, so the next turn resumes the same file.
  let effSid? := if harness != "pi" || resumeSid?.isSome then resumeSid? else
    (extraEnv.find? (·.1 == "PI_CODING_AGENT_DIR")).map fun (_, dir) => s!"{dir}/sessions/mission.jsonl"

  -- Best-effort initial baseline git checkpoint (`Turn 0`) before the first turn (zero `.git/index.lock` contention)
  let shortLabel := ((prompt.trimAscii.toString.splitOn "\n").headD "").take 72 |>.toString
  if prevTurns == 0 then
    discard <| captureCheckpoint effectiveCwd id 0 s!"pre-{generation}" shortLabel

  let startEpoch ← nowEpoch
  let initState : LocalRunState := {
    runId := id
    generation := generation
    harness := harness
    cwd := effectiveCwd
    worktreePath? := createdWtPath?.orElse (fun _ => prevState?.bind (·.worktreePath?))
    permissionMode := permissionMode
    text := ""
    done := false
    resumed := resumeSid?.isSome
    sessionId? := effSid?
    activities := #[]
    turnCount := prevTurns
    model? := model?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    lastProgressEpoch := startEpoch
    receiptRunId? := receiptRunId?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
  }
  let state? ← mgr.registration.atomically do
    if !(← launchAllowed) then return none
    setCallbacksFor mgr id callbacks
    if harness == "claudecode" && extraEnv.isEmpty then
      return some (← upsertRunStateRef mgr id initState)
    -- One-shot readers and non-reusable warm processes retain their own state
    -- until EOF; never reset the previous generation's ref in place.
    let r ← IO.mkRef initState
    mgr.mu.atomically do
      mgr.runsRef.modify fun runs => (runs.filter (fun p => p.1 != id)).push (id, r)
    return some r
  let some stRef := state? | return .error "launch_fenced"
  callbacks.onOutputEvent (.obj #[("text", .str ""), ("reset", .bool true), ("activities", .arr #[])])

  if harness == "claudecode" then
    let result ← launchOrReuseWarmClaude mgr id actualBin effectiveCwd prompt model? effort? effSid? permissionMode imagePaths stRef extraEnv launchAllowed
    match result with
    | .error e =>
      stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some e }
      return .error e
    | .ok () =>
      return .ok (← stRef.get)
  else
    let resolvedModel? ←
      if harness == "opencode" && extraEnv.any (fun (k, _) => k == "OPENCODE_CONFIG_CONTENT") then
        pure model?
      else if harness == "opencode" then
        let (defModel?, provNames, cfgModels) ← readLocalOpenCodeConfigInfo
        let firstChoice := resolveOpenCodeModelForLocal model? defModel? (provNames.map Prod.fst) cfgModels
        let needsCliProbe :=
          defModel?.isNone && cfgModels.isEmpty &&
          (match model? with
           | none => false
           | some m =>
             let t := m.trimAscii.toString
             t.startsWith "builtin/" || t.startsWith "sandboxed-sh/" || !(t.contains '/'))
        if needsCliProbe then
          match ← probeOpenCodeModels actualBin with
          | .ok probed =>
            let probedIds := probed.map Prod.fst
            pure (resolveOpenCodeModelForLocal model? probedIds[0]? #[] probedIds)
          | .error _ => pure firstChoice
        else
          pure firstChoice
      else
        pure model?
    let invocation := buildOneShotHarnessInvocation harness prompt resolvedModel? effort? effSid? permissionMode imagePaths
    let baseArgs := invocation.args
    -- Codex CLI strips MCP stdio child environments to a small fixed allowlist unless
    -- `mcp_servers.sandboxed.env_vars` names `SANDBOXED_SH_MISSION_ID`. When a local Codex run
    -- uses the user's `~/.codex/config.toml` `[mcp_servers.sandboxed]` entry (no proxy overlay),
    -- forward `SANDBOXED_SH_MISSION_ID` explicitly so delegated `start_mission` calls stay parented.
    let codexMcpEnvArgs ← do
      if harness != "codex" || id.trimAscii.isEmpty || extraArgs.any (·.startsWith "mcp_servers.sandboxed.") then
        pure #[]
      else
        let codexHomeOpt := (extraEnv.find? (fun (k, _) => k == "CODEX_HOME")).map Prod.snd
        let envCodexHome ← IO.getEnv "CODEX_HOME"
        let envHome ← IO.getEnv "HOME"
        let cfgPath? :=
          match codexHomeOpt.orElse (fun _ => envCodexHome) with
          | some ch => if ch.trimAscii.isEmpty then none else some s!"{ch.trimAscii.toString}/config.toml"
          | none => envHome.filter (!·.trimAscii.isEmpty) |>.map (fun h => s!"{h.trimAscii.toString}/.codex/config.toml")
        let hasSandboxedMcp ← match cfgPath? with
          | none => pure false
          | some p =>
            let txt ← try IO.FS.readFile p catch _ => pure ""
            pure ((txt.splitOn "[mcp_servers.sandboxed]").length > 1)
        if hasSandboxedMcp then
          pure #["-c", "mcp_servers.sandboxed.env_vars=[\"SANDBOXED_SH_MISSION_ID\",\"MISSION_ID\"]"]
        else
          pure #[]
    let outputArgs := if harness == "codex" then #["-c", codexOutputBudget] else #[]
    let effExtraArgs := extraArgs ++ codexMcpEnvArgs ++ outputArgs
    -- Extra arguments go right after the subcommand (`codex exec -c ...`).
    let cliArgs :=
      if effExtraArgs.isEmpty || baseArgs.isEmpty then baseArgs
      else if harness == "antigravity" then effExtraArgs ++ baseArgs
      else (baseArgs.extract 0 1) ++ effExtraArgs ++ (baseArgs.extract 1 baseArgs.size)
    let envPairs := (← currentEnvPairs).filter (fun (k, _) =>
      k != "SANDBOXED_SH_MISSION_ID" && !extraEnv.any (fun (ek, _) => ek == k)) ++ extraEnv
    let mut envStrs := envPairs.map fun (k, v) => s!"{k}={v}"
    if !id.trimAscii.isEmpty && !envPairs.any (fun (k, _) => k == "SANDBOXED_SH_MISSION_ID") then
      envStrs := envStrs.push s!"SANDBOXED_SH_MISSION_ID={id.trimAscii.toString}"
    if !envPairs.any (fun (k, _) => k == "NO_COLOR") then
      envStrs := envStrs.push "NO_COLOR=1"
    if harness == "opencode" && !envPairs.any (fun (k, _) => k == "OPENCODE_PERMISSION") && permissionMode != .plan then
      envStrs := envStrs.push "OPENCODE_PERMISSION={\"*\":\"allow\"}"
    if harness == "antigravity" && parseGoalPrompt? prompt == some "" then
      stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some "/goal requires a non-empty objective." }
      return .error "/goal requires a non-empty objective."
    let trackRef ← IO.mkRef ({} : OneShotStreamTrack)
    let registerGroup := fun (g : HarnessProcessGroup) => mgr.mu.atomically do
      let pids ← mgr.activeGroupsRef.get
      mgr.activeGroupsRef.set ((pids.filter (fun (k, _) => k != id)).push (id, g))
    let spawnRegistered : IO SpawnedPgrp → IO HarnessProcessGroup := fun spawn => mgr.registration.atomically do
      if !(← launchAllowed) then throw <| IO.userError "launch_fenced"
      let child ← spawn
      if let some flag := callbacks.oneShotSpawned? then flag.set true
      let sp := { (← ownGroup child) with afterReap := afterOneShotReap }
      registerGroup sp
      return sp
    let handleLine : String → IO Unit := makeOneShotLineHandler mgr id harness stRef trackRef true
    let publishTurn := fun (code : UInt32) (errPath? : Option String) => do
      let postTurnIdx := prevTurns + 1
      discard <| captureCheckpoint effectiveCwd id postTurnIdx s!"post-{generation}" s!"Turn {postTurnIdx}"
      if !(← launchAllowed) then return
      sendThought mgr id trackRef true true
      let priorErr? := (← stRef.get).error?
      let err? ← oneShotExitError harness code errPath? priorErr?
      let echoSnap := (← trackRef.get).echo
      stRef.modify fun s => {
        s with
        text := if err?.isNone then finalizeGoalEchoText s.text echoSnap else s.text
        done := true
        exitCode? := some (Int.ofNat code.toNat)
        error? := err?
        turnCount := s.turnCount + 1
      }
      let finalSnap ← stRef.get
      let cb := callbacks
      if !finalSnap.text.isEmpty && err?.isNone then
        cb.onStructuredEvent "assistant_message" (.obj #[("content", .str finalSnap.text)])
      if let some em := err? then
        cb.onStructuredEvent "error" (oneShotErrorPayload finalSnap em)
      cb.onOutputEvent (.obj #[
        ("text", .str ""),
        ("reset", .bool false),
        ("state", finalSnap.toPollJVal)
      ])
      cb.onTurnFinished finalSnap
    let finishTurn : HarnessProcessGroup → UInt32 → Option String → IO Unit := fun g code errPath? => do
      let owned ← mgr.mu.atomically do
        let pids ← mgr.activeGroupsRef.get
        let live ← pids.filterM fun (_, h) => return !(← g.state.ptrEq h.state)
        if live.size == pids.size then return false
        mgr.activeGroupsRef.set live
        return true
      if !owned then return
      -- A stop between claiming completion and publishing it can fence the
      -- callback. Run the same generation-bound finalizer in either case.
      try publishTurn code errPath? finally finalizeReapedGroup g

    if harness == "opencode" && imagePaths.isEmpty && !OrbBin.GoogleAiPlan.isPlanModel (resolvedModel?.getD "") then
      let trimmedPrompt := prompt.trimAscii.toString
      let goalObj? := parseGoalPrompt? trimmedPrompt
      if goalObj? == some "" then
        stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some "/goal requires a non-empty objective." }
        return .error "/goal requires a non-empty objective."
      let isPlanPrompt := trimmedPrompt == "/plan" || trimmedPrompt.startsWith "/plan "
      let delivered := if isPlanPrompt && trimmedPrompt.length > 6 then (trimmedPrompt.drop 6).trimAscii.toString else prompt
      let turn : OpenCodeAcpTurn := {
        cwd := effectiveCwd, prompt := delivered, model? := resolvedModel?, effort? := effort?,
        sessionId? := effSid?, plan := permissionMode == .plan || isPlanPrompt,
        goalObjective? := goalObj? }
      let (_, receipt) ← IO.FS.createTempFile
      let acpEnv := (envStrs.filter (!·.startsWith "ORB_COMPACTION_RECEIPT=")).push s!"ORB_COMPACTION_RECEIPT={receipt}"
      let .ok sp ← (spawnRegistered (spawnAcp actualBin acpEnv turn)).toBaseIO
        | do
          discard <| (IO.FS.removeFile receipt).toBaseIO
          return .error "acp_launch_failed_or_fenced"
      discard <| IO.asTask (prio := .dedicated) do
        let code ← try driveOpenCodeAcpTurn sp acpEnv receipt turn handleLine (fun _ => pure ())
          catch e => do
            handleLine (renderCompact (.obj #[("type", .str "error"), ("error", .obj #[("message", .str s!"Failed to start opencode: {e}")])]))
            pure 1
        discard <| (IO.FS.removeFile receipt).toBaseIO
        finishTurn sp code none
      return .ok (← stRef.get)

    -- The prompt reaches the harness on stdin through a private file the launch shell opens
    -- and unlinks; it is never an exec argument (`docs/specs/harness-prompt-transport.md`).
    let promptFile ← match invocation.stdinPrompt? with
      | none => pure ""
      | some p => match ← (writeOneShotPromptFile p).toBaseIO with
        | .ok path => pure path.toString
        | .error e =>
          stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some s!"{e}" }
          return .error s!"Failed to stage the {harness} prompt: {e}"
    let dropPromptFile : IO Unit :=
      unless promptFile.isEmpty do discard <| (IO.FS.removeFile promptFile).toBaseIO
    let stdinFromPromptFile (ref : String) : String :=
      s!"if [ -n \"{ref}\" ]; then exec 0<\"{ref}\"; rm -f -- \"{ref}\"; fi; "

    let cliCommand := if harness == "opencode" then OrbBin.OpenCodeCompaction.withCliPauseReceipt "\"$@\"" else "\"$@\""
    if let (some spoolDir, some safeId) := (mgr.spoolDir?, sanitizeSpoolId? id) then
      let spoolPrepared ← (do
        IO.FS.createDirAll spoolDir
        let spoolPath := spoolDir / s!"{safeId}.jsonl"
        let exitPath := spoolDir / s!"{safeId}.exit"
        IO.FS.writeFile spoolPath ""
        discard <| (IO.FS.removeFile exitPath).toBaseIO
        discard <| (IO.FS.removeFile (spoolDir / s!"{safeId}.exit.tmp")).toBaseIO
        let spoolHandle ← IO.FS.Handle.mk spoolPath .read
        pure (spoolPath, exitPath, spoolHandle)).toBaseIO
      if let .ok (spoolPath, exitPath, spoolHandle) := spoolPrepared then
        let shScript :=
          stdinFromPromptFile "$4" ++
          "spool=\"$2\"; exitf=\"$3\"; errf=\"$5\"; if cd \"$1\"; then shift 5; (umask 077; : > \"$errf\"); " ++ cliCommand ++ " >> \"$spool\" 2>> \"$errf\"; ec=$?; else ec=$?; fi; printf '%s\\n' \"$ec\" > \"$exitf.tmp\" && mv -f \"$exitf.tmp\" \"$exitf\"; exit \"$ec\""
        let errPath := oneShotStderrPath spoolPath.toString
        let shArgs := #["-c", shScript, "sh", effectiveCwd, spoolPath.toString, exitPath.toString, promptFile, errPath,
          actualBin] ++ cliArgs
        let spawned ← match ← (spawnRegistered (spawnPgrp "/bin/sh" shArgs envStrs (pipeStdin := false) (nullStdio := true) (pipeStdout := false))).toBaseIO with
          | .error e =>
            dropPromptFile
            stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some s!"{e}" }
            return .error s!"Failed to start {harness}: {e}"
          | .ok sp => pure sp
        let startTicks? ← readLinuxProcStartTicks? spawned.pid
        let bootId? ← readLinuxBootId?
        let manifest : PersistedOneShotRun := {
          id := id
          harness := harness
          cwd := effectiveCwd
          pid := spawned.pid
          generation := generation
          startTicks? := startTicks?
          bootId? := bootId?
          model? := initState.model?
          sessionId? := effSid?
          resumed := effSid?.isSome
          turnCount := prevTurns
          startedAt := startEpoch
          spoolPath := spoolPath.toString
          exitPath := exitPath.toString
          receiptRunId? := initState.receiptRunId?
        }
        discard <| (writePersistedRunManifest spoolDir safeId manifest).toBaseIO
        discard <| IO.asTask (prio := .dedicated) do
          let onWatchdog := fun (msg : String) =>
            stRef.modify fun s => { s with error? := some msg }
          let code ← tailSpoolUntilExit spoolHandle exitPath spawned ByteArray.empty handleLine harness onWatchdog
            (flushPendingStructuredDelta mgr id trackRef true false)
          flushPendingStructuredDelta mgr id trackRef true true
          finishTurn spawned code (some errPath)
        return .ok (← stRef.get)

    -- Keep stderr (otherwise discarded) in a private mkstemp file for the failure message.
    let (_, errFp) ← IO.FS.createTempFile
    let foregroundCmd := if harness == "opencode" then cliCommand else "exec " ++ cliCommand
    let shArgs := #["-c", stdinFromPromptFile "$2" ++ "f=\"$3\"; cd \"$1\" && shift 3 && " ++ foregroundCmd ++ " 2>\"$f\"", "sh",
      effectiveCwd, promptFile, errFp.toString, actualBin] ++ cliArgs
    let spawned ← match ← (spawnRegistered (spawnPgrp "/bin/sh" shArgs envStrs (pipeStdin := false) (nullStdio := true) (pipeStdout := true))).toBaseIO with
      | .error e =>
        dropPromptFile
        stRef.modify fun s => { s with done := true, exitCode? := some 1, error? := some s!"{e}" }
        return .error s!"Failed to start {harness}: {e}"
      | .ok sp => pure sp

    discard <| IO.asTask (prio := .dedicated) do
      let mut buf := ByteArray.empty
      let mut keep := true
      while keep do
        match ← (readFdChunk spawned.stdoutFd 16384).toBaseIO with
        | .error _ => keep := false
        | .ok chunk =>
          if chunk.isEmpty then keep := false
          else
            let (lines, rem) := drainNewlineByteLines (buf ++ chunk)
            buf := rem
            for ln in lines do
              handleLine ln
      closeFdRaw spawned.stdoutFd
      finishTurn spawned (← spawned.waitExit) (some errFp.toString)
    return .ok (← stRef.get)

/-- Reattach to any persisted file-spooled one-shot runs left behind by a previous `orb-locald`
    instance (either still running or completed while `orb-locald` was down). Idempotent and
    serialized by `mgr.reattachMu` so concurrent startup polls observe the recovered runs. -/
def ensurePersistedRunsReattached
    (mgr : WarmHarnessManager)
    (mkCallbacks : String → HarnessCallbacks) : IO Unit := do
  if ← mgr.reattachedRef.get then return ()
  mgr.reattachMu.atomically do
    if ← mgr.reattachedRef.get then return ()
    let some spoolDir := mgr.spoolDir?
      | do mgr.reattachedRef.set true; return ()
    let entries ← match ← spoolDir.readDir.toBaseIO with
      | .ok es => pure es
      | .error _ =>
        mgr.reattachedRef.set true
        return ()
    let nowSec ← nowEpoch
    for entry in entries do
      let fname := entry.fileName
      if !fname.endsWith ".json" then continue
      let safeId := (fname.dropEnd 5).toString
      let raw ← match ← (IO.FS.readFile entry.path).toBaseIO with
        | .ok s => pure s
        | .error _ => continue
      let .ok jv := OrbBin.Json.parse raw | continue
      let some m := PersistedOneShotRun.fromJVal? jv | continue
      if (← mgr.runsRef.get).any (fun (k, _) => k == m.id) then continue
      let spoolPath := System.FilePath.mk m.spoolPath
      let exitPath := System.FilePath.mk m.exitPath
      if !(← spoolPath.pathExists) then
        removeSpoolArtifacts spoolDir safeId
        continue
      let alive ← isAnchoredProcessAlive m.pid m.startTicks? m.bootId?
      let ageSec := if nowSec >= m.startedAt then nowSec - m.startedAt else 0
      if !alive && ageSec > 86400 then
        removeSpoolArtifacts spoolDir safeId
        continue
      let spoolHandle ← match ← (IO.FS.Handle.mk spoolPath .read).toBaseIO with
        | .ok h => pure h
        | .error _ => continue
      let initState : LocalRunState := {
        runId := m.id
        harness := m.harness
        cwd := m.cwd
        generation := m.generation
        done := false
        resumed := m.resumed
        sessionId? := m.sessionId?
        activities := #[]
        turnCount := m.turnCount
        model? := m.model?
        lastProgressEpoch := nowSec
        receiptRunId? := m.receiptRunId?
      }
      let cb := mkCallbacks m.id
      let stRef ← IO.mkRef initState
      let trackRef ← IO.mkRef ({} : OneShotStreamTrack)
      mgr.mu.atomically do
        mgr.runsRef.modify fun runs => (runs.filter (fun p => p.1 != m.id)).push (m.id, stRef)
      setCallbacksFor mgr m.id cb
      -- Synchronously replay all bytes already written to the spool before returning.
      let replayLine := makeOneShotLineHandler mgr m.id m.harness stRef trackRef false
      let remBuf ← drainSpoolAvailable spoolHandle ByteArray.empty replayLine
      if !alive then
        if !remBuf.isEmpty then
          if let some tail := String.fromUTF8? remBuf then
            if !tail.trimAscii.toString.isEmpty then
              replayLine tail
        let code := (← readExitCodeFile? exitPath).getD 137
        let priorErr? := (← stRef.get).error?
        let err? ← oneShotExitError m.harness code (some (oneShotStderrPath m.spoolPath)) priorErr?
        let echoSnap := (← trackRef.get).echo
        stRef.modify fun s => {
          s with
          text := if err?.isNone then finalizeGoalEchoText s.text echoSnap else s.text
          done := true
          exitCode? := some (Int.ofNat code.toNat)
          error? := err?
          turnCount := s.turnCount + 1
        }
      else
        let g ← reattachedGroup m.pid m.startTicks? m.bootId?
        mgr.mu.atomically do
          mgr.activeGroupsRef.modify fun pids => (pids.filter (fun (k, _) => k != m.id)).push (m.id, g)
        let liveLine := makeOneShotLineHandler mgr m.id m.harness stRef trackRef true
        discard <| IO.asTask (prio := .dedicated) do
          let onWatchdog := fun (msg : String) =>
            stRef.modify fun s => { s with error? := some msg }
          let code ← tailSpoolUntilExit spoolHandle exitPath g remBuf liveLine m.harness onWatchdog
            (flushPendingStructuredDelta mgr m.id trackRef true false)
          flushPendingStructuredDelta mgr m.id trackRef true true
          let owned ← mgr.mu.atomically do
            let pids ← mgr.activeGroupsRef.get
            let live ← pids.filterM fun (_, h) => return !(← g.state.ptrEq h.state)
            if live.size == pids.size then return false
            mgr.activeGroupsRef.set live
            return true
          if !owned then return ()
          let priorErr? := (← stRef.get).error?
          let err? ← oneShotExitError m.harness code (some (oneShotStderrPath m.spoolPath)) priorErr?
          let echoSnap := (← trackRef.get).echo
          stRef.modify fun s => {
            s with
            text := if err?.isNone then finalizeGoalEchoText s.text echoSnap else s.text
            done := true
            exitCode? := some (Int.ofNat code.toNat)
            error? := err?
            turnCount := s.turnCount + 1
          }
          let finalSnap ← stRef.get
          if !finalSnap.text.isEmpty && err?.isNone then
            cb.onStructuredEvent "assistant_message" (.obj #[("content", .str finalSnap.text)])
          if let some em := err? then
            cb.onStructuredEvent "error" (oneShotErrorPayload finalSnap em)
          cb.onOutputEvent (.obj #[
            ("text", .str ""),
            ("reset", .bool false),
            ("state", finalSnap.toPollJVal)
          ])
          cb.onTurnFinished finalSnap
    mgr.reattachedRef.set true

end OrbBin.ClaudeControl
