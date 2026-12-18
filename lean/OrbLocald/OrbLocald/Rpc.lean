import OrbLocald.RpcState
import Std.Sync.Mutex
import LeanSys
import Orb.Kernel
import Orb.LaunchAdmission
import OrbNetLeaf
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.Sqlite
import OrbBin.GitWorkspace
import OrbBin.ClaudeControl
import OrbBin.HarnessProxy
import OrbBin.GoogleAiPlan
import OrbLocald.Spec
import OrbLocald.NativeChrome

/-
  OrbLocald.Rpc — Loopback JSON-RPC & transport proxy bridge for Orb desktop:
    - All 89 desktop IPC commands (`88` commands + `plugin:app|version`)
    - `transport_bridge_configure` with 6 dedicated live SSE stream shard sockets,
      0ms local OPTIONS CORS preflight, DoH (`1.1.1.1` / `8.8.8.8`), and
      3-way failover (`orbcore.thomas.md` <-> `agent-backend.nico-best-pc-ever.ovh` <-> `agent-backend.thomas.md`)
    - `Channel<T>` subscription token & queued event delivery (`*_subscribe` / `*_unsubscribe` / `__orb_poll_events`)
    - Paloma Secure Enclave approval signer delegation (`orb-signer`) & grace gate
-/
namespace OrbLocald.Rpc
open OrbBin.Json
open OrbLocald.Spec

/-- Record an upstream RTT sample (`orb_rtt_ewma_step`) and clear cooldown on `origin`, returning updated `srttMs`. -/
def recordOriginSuccess (stRef : IO.Ref LocaldState) (origin : String) (sampleMs : UInt32) : IO UInt32 := do
  stRef.modifyGet fun s =>
    let cur := (s.originHealth.find? (fun h => h.origin == origin)).getD { origin := origin }
    let packed := Orb.Kernel.rttEwmaStep cur.srttMs cur.rttVarMs sampleMs
    let nextSrtt : UInt32 := (packed &&& 0xFFFFFFFF).toUInt32
    let nextVar : UInt32 := ((packed >>> 32) &&& 0xFFFFFFFF).toUInt32
    let updated : OriginHealthEntry := {
      origin := origin
      srttMs := nextSrtt
      rttVarMs := nextVar
      consecutiveFailures := 0
      cooldownUntilMs := 0
    }
    let others := s.originHealth.filter (fun h => h.origin != origin)
    (nextSrtt, { s with originHealth := others.push updated })

/-- Record an upstream transport or 5xx/429 failure on `origin`, placing it into a 20s failover cooldown. -/
def recordOriginFailure (stRef : IO.Ref LocaldState) (origin : String) (nowMs : Nat) (cooldownMs : Nat := 20000) : IO Unit := do
  stRef.modify fun s =>
    let cur := (s.originHealth.find? (fun h => h.origin == origin)).getD { origin := origin }
    let updated : OriginHealthEntry := {
      cur with
      consecutiveFailures := cur.consecutiveFailures + 1
      cooldownUntilMs := nowMs + cooldownMs
    }
    let others := s.originHealth.filter (fun h => h.origin != origin)
    { s with originHealth := others.push updated }

/-- Check whether `orb-locald` may safely exit after its parent shell process (`ORB_PARENT_PID`) exits.
    Returns `false` while any local-origin run is still active or unsynchronized, or while any
    interactive tool slot is awaiting an answer, so background local work is never cut short. -/
def LocaldState.canExitOnOrphanParent (st : LocaldState) : Bool :=
  !st.localOrigins.any (fun e => e.localRunActive || e.localSyncPending) &&
  !st.toolHub.runs.any (fun r => r.activeCount > 0)

/-- Decide whether an orphaned `orb-locald` should shut down after `ORB_PARENT_PID` is no longer alive. -/
def shouldExitForDeadParent (parentPid? : Option Int64) (stRef : IO.Ref LocaldState) : IO Bool := do
  match parentPid? with
  | none => return false
  | some ppid =>
    if ppid ≤ 1 then return false
    -- `kill(ppid, 0)` returns `0` when alive or `EPERM` (`1`) if alive under different credentials; `ESRCH` (`3`) means gone.
    let rc ← OrbBin.PosixExt.killSig ppid 0
    if rc == 0 || rc == 1 then
      return false
    let st ← stRef.get
    return st.canExitOnOrphanParent

def LocaldState.bindingsSnapshotJson (st : LocaldState) : JVal :=
  .obj #[("revision", JVal.nat st.bindingsRevision), ("bindings", .obj st.bindingsEntries)]

def LocaldState.activeInteractionJson (st : LocaldState) (runId : String) : JVal :=
  let clean := runId.trimAscii.toString
  if clean.isEmpty then .null
  else
    match (st.toolHub.findRun? clean).bind RunToolSlotTable.firstActiveSlot? with
    | some slot => slot.toClientRequestJson
    | none      => .null

def LocaldState.enqueueTokenEvent (st : LocaldState) (tok : Nat) (payload : JVal) : LocaldState :=
  let nextSeq := st.sseSeq + 1
  let evObj : JVal := .obj #[("token", JVal.nat tok), ("seq", JVal.nat nextSeq), ("payload", payload)]
  let nextSse := st.sseSubscribers.map fun (sid, q) => (sid, q.push evObj)
  let q0 := st.queuedChannelEvents.push (tok, nextSeq, payload)
  let q := if q0.size > 4096 then q0.extract (q0.size - 2048) q0.size else q0
  { st with
      queuedChannelEvents := q
      sseSeq := nextSeq
      sseSubscribers := nextSse }

def LocaldState.enqueueNamedEvent (st : LocaldState) (eventName : String) (payload : JVal) : LocaldState :=
  let evObj : JVal := .obj #[("event", .str eventName), ("payload", payload)]
  let nextSse := st.sseSubscribers.map fun (sid, q) => (sid, q.push evObj)
  { st with sseSeq := st.sseSeq + 1, sseSubscribers := nextSse }

def LocaldState.publishChannelEvent (st : LocaldState) (channel : String) (payload : JVal) (target? : Option String := none) : LocaldState :=
  let matching := st.subscriptions.filter fun e =>
    e.active && e.channel == channel &&
    (match target?, e.target? with
     | some reqT, some subT => reqT == subT
     | _, _ => true)
  matching.foldl (fun acc e => acc.enqueueTokenEvent e.token payload) st

def LocaldState.publishInteractionSnapshot (st : LocaldState) (runId : String) : LocaldState :=
  let clean := runId.trimAscii.toString
  let snap := st.activeInteractionJson clean
  (st.subscriptions.filter fun e =>
      e.active && e.channel == "local_interaction" &&
      (match e.target? with | none => true | some t => t == clean)).foldl
    (fun acc e => acc.enqueueTokenEvent e.token snap) st

def LocaldState.subscribe (st : LocaldState) (channel : String) (initialEvent? : Option JVal := none)
    (target? : Option String := none) : (Nat × LocaldState) :=
  let tok := st.nextSubToken
  let entry : SubscriptionEntry := { token := tok, channel := channel, target? := target?, active := true }
  let st1 := { st with nextSubToken := tok + 1, subscriptions := st.subscriptions.push entry }
  let st2 := match initialEvent? with
    | some ev => st1.enqueueTokenEvent tok ev
    | none    => st1
  (tok, st2)

def LocaldState.unsubscribe (st : LocaldState) (tok : Nat) : LocaldState :=
  { st with
      subscriptions := st.subscriptions.filter (fun e => e.token != tok && e.active),
      queuedChannelEvents := st.queuedChannelEvents.filter (fun (t, _, _) => t != tok) }

def LocaldState.clearAllSubscriptions (st : LocaldState) : LocaldState :=
  { st with subscriptions := #[], queuedChannelEvents := #[] }

def LocaldState.registerSseSubscriber (st : LocaldState) : (Nat × LocaldState) :=
  let sid := st.nextSseSubId
  let seeded := st.queuedChannelEvents.map fun (tok, seq, payload) =>
    JVal.obj #[("token", JVal.nat tok), ("seq", JVal.nat seq), ("payload", payload)]
  (sid, { st with nextSseSubId := sid + 1, sseSubscribers := st.sseSubscribers.push (sid, seeded) })

def LocaldState.unregisterSseSubscriber (st : LocaldState) (sid : Nat) : LocaldState :=
  { st with sseSubscribers := st.sseSubscribers.filter (fun (id, _) => id != sid) }

def LocaldState.drainSseSubscriber (st : LocaldState) (sid : Nat) : (Array JVal × LocaldState) :=
  match st.sseSubscribers.find? (fun (id, _) => id == sid) with
  | none => (#[], st)
  | some (_, q) =>
    if q.isEmpty then (#[], st)
    else
      let nextSubs := st.sseSubscribers.map fun (id, cur) => if id == sid then (id, #[]) else (id, cur)
      (q, { st with sseSubscribers := nextSubs })

def notifySseWakeups : IO Unit :=
  sseWakeFds.atomically do
    let fds ← get
    for (_, wfd) in fds do
      discard <| LeanSys.Posix.writeAll wfd (ByteArray.mk #[1]) false

/-- Validate loopback host + ≥32-byte non-placeholder per-launch bearer token via `verifyLocaldRpcAuth`. -/
def checkRpcAuth (remoteHost : String) (providedToken : String) (expectedToken : String) : Bool :=
  let isLoop : UInt8 :=
    if remoteHost == "127.0.0.1" || remoteHost == "localhost" || remoteHost == "::1" then 1 else 0
  let isPlaceholder : Bool :=
    expectedToken == "orb-locald-default-token" || expectedToken == "dev-token" || expectedToken == "default"
  let tokLen : UInt32 :=
    if isPlaceholder then 0 else UInt32.ofNat (min expectedToken.utf8ByteSize 65535)
  let tokOk : UInt8 := if !isPlaceholder && LeanSys.Auth.ctEqString providedToken expectedToken then 1 else 0
  verifyLocaldRpcAuth isLoop tokOk tokLen == 1

/-- Check whether an HTTP `Origin` header is an allowed local desktop shell origin (never wildcard `*`),
    rejecting CR/LF/NUL control characters so header reflection is impossible. -/
def isAllowedLocaldOrigin (origin? : Option String) : Bool :=
  match origin? with
  | none => true
  | some raw =>
    if raw.toList.any (fun c => c == '\r' || c == '\n' || c.toNat == 0) then false
    else
      let o := raw.trimAscii.toString
      o.isEmpty || o == "null" || o == "file://" || o == "orb://localhost" || o == "tauri://localhost" ||
      o.startsWith "http://127.0.0.1:" || o.startsWith "http://localhost:" ||
      o == "http://127.0.0.1" || o == "http://localhost"

/-- Canonical list of all desktop IPC commands (`plugin:app|version` + native RPCs). -/
def supportedDesktopCommands : Array String := #[
  "plugin:app|version",
  "desktop_bootstrap",
  "transport_bridge_configure",
  "desktop_connection_load", "desktop_connection_save", "desktop_session_refresh",
  "desktop_prefs_load", "desktop_prefs_patch",
  "ui_cache_get", "ui_cache_put", "ui_cache_clear",
  "native_chrome_sync_state", "native_chrome_get_rows", "native_chrome_toggle_expand",
  "native_chrome_move_admit", "native_chrome_palette_query",
  "diagnostics_append",
  "reveal_logs", "local_machine_metrics", "paloma_ssh_pubkey",
  "open_url", "reveal_download", "save_file_as", "set_window_theme", "mistral_usage_sign_in",
  "approval_key_status", "approval_key_create", "approval_sign",
  "pending_requests_list", "pending_requests_approve",
  "pending_decide", "pending_decision_answer", "decision_mode", "decision_mode_get", "decision_mode_set",
  "approval_grace_until", "set_approval_grace", "biometric_status", "biometric_authenticate",
  "client_link_active", "client_link_flush", "client_link_connect",
  "client_link_set_capabilities", "client_link_start_result",
  "local_binding_set", "local_bindings_refresh", "local_bindings_subscribe", "local_bindings_unsubscribe",
  "local_origin_launch", "local_origin_list", "local_origin_confirm", "local_origin_disconnect",
  "local_run_launch", "local_run_reconcile",
  "local_interaction", "local_interaction_subscribe", "local_interaction_unsubscribe", "local_interaction_answer",
  "local_agents_cyber_capabilities", "local_codex_speed_options", "local_agents_scan",
  "local_antigravity_models", "local_claude_models", "local_opencode_models", "local_agents_workspace", "local_agents_directory",
  "local_agents_write", "local_agents_poll", "local_agents_subscribe", "local_agents_unsubscribe", "local_agents_stop",
  "local_wakeups_sync", "local_wakeups_cancel", "local_wakeups_discard", "local_inbox_sync",
  "local_session_git", "local_machine_transfer", "local_machine_identity",
  "pick_upload_files", "pick_upload_folder", "grant_upload_folder", "revoke_upload_folder",
  "pick_working_directory", "read_upload_file", "read_upload_file_chunk", "stat_upload_file",
  "stage_upload_file", "stage_upload_file_from_path", "browse_local_files",
  "project_context_file", "project_context_prepare", "project_skills_prepare",
  "project_context_status", "project_context_subscribe", "project_context_unsubscribe",
  "project_context_sync", "project_context_disconnect", "project_context_workers", "project_context_stop",
  "software_inventory", "software_update", "software_cancel",
  "local_skills_status", "local_skills_sync", "local_skill_source_files", "local_invocable_skills",
  "voice_capability", "voice_prewarm", "voice_transcribe", "voice_cancel",
  "voice_record_start", "voice_record_level", "voice_record_stop", "voice_record_cancel",
  "local_checkpoints_list", "local_checkpoint_diff", "local_checkpoint_restore",
  "local_worktree_status", "local_worktree_create", "local_worktree_remove",
  "local_permission_mode_set"
]

structure InvocableSkill where
  name        : String
  description : Option String
  path        : String
  deriving Repr, DecidableEq

/-- `(globalRel, projectRel)` matching desktop `HARNESS_TARGETS`. -/
def harnessSkillTargets (harness : String) : Option (String × String) :=
  match harness with
  | "claudecode"  => some (".claude/skills", ".claude/skills")
  | "codex"       => some (".codex/skills", ".agents/skills")
  | "antigravity" => some (".gemini/config/skills", ".agents/skills")
  | "opencode"    => some (".config/opencode/skills", ".opencode/skills")
  | "grok"        => some (".grok/skills", ".grok/skills")
  | "vibe"        => some (".vibe/skills", ".vibe/skills")
  | _             => none

def validSkillIdentifier (name : String) : Bool :=
  !name.isEmpty && name.length ≤ 64 && (name.splitOn "..").length == 1 &&
    name.toList.all fun c =>
      ('a' ≤ c && c ≤ 'z') || ('A' ≤ c && c ≤ 'Z') || ('0' ≤ c && c ≤ '9') || c == '.' || c == '_' || c == '-'

private def extractSkillDescription (content : String) : Option String := Id.run do
  let text := content.replace "\r\n" "\n"
  if text.startsWith "---\n" then
    let rest := (text.drop 4).toString
    let lines := rest.splitOn "\n"
    let mut inFm := true
    let mut desc? : Option String := none
    let mut body : Array String := #[]
    for line in lines do
      if inFm then
        if line == "---" then inFm := false
        else if line.startsWith "description:" then
          let raw := ((line.drop 12).toString).trimAscii.toString
          let v := if raw.startsWith "\"" && raw.endsWith "\"" && raw.length ≥ 2 then ((raw.drop 1).dropEnd 1).toString else raw
          if !v.isEmpty then desc? := some v
      else
        body := body.push line
    if let some d := desc? then return some d
    let p := (((String.intercalate "\n" body.toList).trimAscii.toString.splitOn "\n\n").head?.getD "").trimAscii.toString
    if p.isEmpty then return none
    return some (if p.length > 220 then (p.take 220).toString else p)
  else
    let p := text.trimAscii.toString
    if p.isEmpty then return none
    let paragraph := (p.splitOn "\n\n").head?.getD p
    return some (if paragraph.length > 220 then (paragraph.take 220).toString else paragraph)

/-- Project skills (`cwd/<projectRel>`) win over global skills (`home/<globalRel>`), sorted by skill name. -/
def invocableSkillsIn (home cwd : System.FilePath) (harness : String) : IO (Except String (Array InvocableSkill)) := do
  let some (globalRel, projectRel) := harnessSkillTargets harness
    | return .error "Unknown skill harness"
  let mut found : Array InvocableSkill := #[]
  for root in #[cwd / projectRel, home / globalRel] do
    let entries ← try root.readDir catch _ => pure #[]
    for entry in entries do
      let name := entry.fileName
      if validSkillIdentifier name && !(found.any (fun s => s.name == name)) then
        let md := entry.path / "SKILL.md"
        let st ← OrbBin.PosixExt.statPath md.toString
        if st.exists_ && st.isReg && !st.isSymlink then
          let raw ← try IO.FS.readFile md catch _ => pure ""
          found := found.push { name := name, description := extractSkillDescription raw, path := md.toString }
  return .ok (found.qsort (fun a b => a.name < b.name))

def selectLocalSkillsIn (home cwd : System.FilePath) (harness prompt : String) : IO (Except String (Array (String × String × UInt8))) := do
  let refs := (prompt.split (fun c => c == ' ' || c == '\t' || c == '\n' || c == '\r')).toArray.filterMap fun w =>
    if w.startsWith "/skill:" then some (w.drop 7).toString else none
  if refs.isEmpty then return .ok #[]
  let skills ← match ← invocableSkillsIn home cwd harness with
    | .ok xs => pure xs
    | .error e => return .error e
  let hKind : UInt8 := if harness == "opencode" then 1 else if harness == "claudecode" then 2 else 0
  let mut selected : Array (String × String × UInt8) := #[]
  for name in refs do
    if selected.any (fun (n, _, _) => n == name) then
      continue
    let skill? := skills.find? (fun s => s.name == name)
    let verdict := Orb.Kernel.skillSlashStep
      hKind
      (if skill?.isSome then 1 else 0)
      0
      (if validSkillIdentifier name then 1 else 0)
      (if name.utf8ByteSize > 0xFFFFFFFF then 0xFFFFFFFF else name.utf8ByteSize.toUInt32)
      64
      selected.size.toUInt32
      8
    let lo := verdict.toUInt32
    if (lo &&& 255) != 0 then
      let code := lo &&& 255
      let msg :=
        if code == 1 || code == 2 then "Invalid /skill: identifier (use at most 64 ASCII letters, numbers, '.', '_' or '-', without '..')"
        else if code == 3 then s!"Selected skill is not delivered to this mission: {name}"
        else if code == 5 then "Select at most 8 distinct skills"
        else "Skill selection rejected"
      return .error msg
    let some sk := skill? | return .error "Selected skill is unavailable"
    selected := selected.push (name, sk.path, ((lo >>> 16) &&& 255).toUInt8)
  return .ok selected

def withLocalSkillDirective (prompt : String) (selected : Array (String × String × UInt8)) : String :=
  if selected.isEmpty then prompt
  else Id.run do
    let mut result := prompt ++ "\n\nSelected skills (load before performing the current request):\n"
    for (rawName, rawPath, strategy) in selected do
      let name := renderCompact (.str rawName)
      let path := renderCompact (.str rawPath)
      if strategy == 1 then
        result := result ++ s!"- Invoke the Skill tool with name {name}. If unavailable, read {path} and follow its instructions.\n"
      else
        result := result ++ s!"- Read {path} and follow the instructions for skill {name}.\n"
    return result

def validateLocalCodexLaunch (prompt model cyberMode : String) (hasImages : Bool) : Except String Unit := do
  let bare := (model.splitOn "/").getLast?.getD model
  let hasRetired := bare == "gpt-daybreak-blue-latest" || bare == "gpt-daybreak-red-latest"
  let mode := cyberMode.trimAscii.toString.toLower
  let explicitCyber := !mode.isEmpty && mode != "automatic"
  let modelCompat :=
    if mode == "standard" then !(bare.startsWith "gpt-daybreak-" || bare == "gpt-5.6-cyber")
    else if mode == "daybreak" then
      bare == "gpt-6-sol" || bare == "gpt-6.1-sol" || bare == "gpt-6-astra" || bare == "gpt-5.6-sol" || bare == "gpt-5.6-cyber"
    else mode.isEmpty || mode == "automatic"
  let goalObj? : Option String := OrbBin.ClaudeControl.parseGoalPrompt? prompt
  let verdict := Orb.Kernel.codexGoalLaunchStep
    (if goalObj?.isSome then 1 else 0)
    (if (goalObj?.map (fun o => !o.isEmpty)).getD false then 1 else 0)
    (if hasImages then 1 else 0)
    (if explicitCyber then 1 else 0)
    1
    (if modelCompat then 1 else 0)
    1
    0
    (if hasRetired then 1 else 0)
  if verdict == 1 then throw "invalid_access_program: the selected model alias is retired."
  if verdict == 2 then throw "invalid_access_program: explicit cyber selection is incompatible with this model."
  if verdict == 5 then throw "unsupported_access_program: native goal continuations cannot confirm a per-turn cyber selection. Choose Automatic explicitly for this goal."
  if verdict == 6 then throw "/goal requires a non-empty objective."
  if verdict == 7 then throw "Goal launches with images are not supported yet; include file paths in the objective."
  if explicitCyber && bare.isEmpty then
    throw "unsupported_access_program: choose an explicit model before selecting a Cyber program. No thread was started."

private def resolveApprovalKeyPath (st : LocaldState) : String :=
  if st.approvalKeyPath.trimAscii.toString.isEmpty then "approval-key.bin" else st.approvalKeyPath

private def resolveApprovalKeyArgs (st : LocaldState) (verb : String) : Array String :=
  #[verb, "--key", resolveApprovalKeyPath st]

private def runOrbSigner (signerBin : String) (subArgs : Array String) (stdinText? : Option String := none) :
    IO (Except (UInt32 × String) JVal) := do
  if !(← System.FilePath.pathExists signerBin) then
    return .error (127, "orb-signer binary not found")
  match stdinText? with
  | none =>
    let child ← IO.Process.spawn {
      cmd := signerBin
      args := subArgs
      stdin := .null
      stdout := .piped
      stderr := .piped
    }
    let outTask ← IO.asTask child.stdout.readToEnd Task.Priority.dedicated
    let errStr ← child.stderr.readToEnd
    let code ← child.wait
    let outStr ← IO.ofExcept outTask.get
    if code != 0 then
      let msg := if errStr.trimAscii.toString.isEmpty then s!"orb-signer exited {code}" else errStr.trimAscii.toString
      return .error (code, msg)
    match OrbBin.Json.parse outStr.trimAscii.toString with
    | .ok jv => return .ok jv
    | .error e => return .error (1, s!"orb-signer JSON parse error: {e}")
  | some txt =>
    let child ← IO.Process.spawn {
      cmd := signerBin
      args := subArgs
      stdin := .piped
      stdout := .piped
      stderr := .piped
    }
    let child' ← do
      let (stdinH, c') ← child.takeStdin
      stdinH.putStr txt
      stdinH.flush
      pure c'
    let outTask ← IO.asTask child'.stdout.readToEnd Task.Priority.dedicated
    let errStr ← child'.stderr.readToEnd
    let code ← child'.wait
    let outStr ← IO.ofExcept outTask.get
    if code != 0 then
      let msg := if errStr.trimAscii.toString.isEmpty then s!"orb-signer exited {code}" else errStr.trimAscii.toString
      return .error (code, msg)
    match OrbBin.Json.parse outStr.trimAscii.toString with
    | .ok jv => return .ok jv
    | .error e => return .error (1, s!"orb-signer JSON parse error: {e}")

private def stopSignerServerProc (srv? : Option SignerServerProc) : IO Unit := do
  if let some srv := srv? then
    try srv.child.kill catch _ => pure ()
    try discard <| srv.child.wait catch _ => pure ()

private def resetSignerServer : IO Unit := do
  signerServerMutex.atomically do
    let prev ← get
    set (none : Option SignerServerProc)
    stopSignerServerProc prev

private def spawnSignerServerProc (signerBin keyPath : String) (graceSecs : Nat) : IO SignerServerProc := do
  let rawChild ← IO.Process.spawn {
    cmd := signerBin
    args := #["serve", "--key", keyPath, "--grace", s!"{graceSecs}"]
    stdin := .piped
    stdout := .piped
    stderr := .null
  }
  let (stdinH, child) ← rawChild.takeStdin
  return { signerBin, keyPath, graceSecs, stdinH, child }

private def signViaOrbSignerServer (signerBin keyPath : String) (graceSecs : Nat) (payload : String) :
    IO (Except (UInt32 × String) JVal) := do
  if !(← System.FilePath.pathExists signerBin) then
    return .error (127, "orb-signer binary not found")
  let reqLine := OrbBin.PosixExt.base64Encode payload.toUTF8 false true ++ "\n"
  signerServerMutex.atomically do
    let tryOnce (srv : SignerServerProc) : IO (Option JVal) := do
      try
        srv.stdinH.putStr reqLine
        srv.stdinH.flush
        let line ← srv.child.stdout.getLine
        let trimmed := line.trimAscii.toString
        if trimmed.isEmpty then
          return none
        match OrbBin.Json.parse trimmed with
        | .ok jv => return some jv
        | .error _ => return none
      catch _ =>
        return none
    let mut cur ← get
    if let some existing := cur then
      if existing.signerBin != signerBin || existing.keyPath != keyPath || existing.graceSecs != graceSecs then
        stopSignerServerProc (some existing)
        cur := none
      else if (← try existing.child.tryWait catch _ => pure (some 1)).isSome then
        stopSignerServerProc (some existing)
        cur := none
    let srv ← match cur with
      | some s => pure s
      | none =>
        try
          let fresh ← spawnSignerServerProc signerBin keyPath graceSecs
          set (some fresh)
          pure fresh
        catch e =>
          set (none : Option SignerServerProc)
          return .error (1, s!"Could not start orb-signer: {e}")
    let reply? ← match ← tryOnce srv with
      | some jv => pure (some jv)
      | none =>
        stopSignerServerProc (some srv)
        set (none : Option SignerServerProc)
        try
          let fresh ← spawnSignerServerProc signerBin keyPath graceSecs
          set (some fresh)
          tryOnce fresh
        catch _ =>
          set (none : Option SignerServerProc)
          pure none
    match reply? with
    | none =>
      let curAfter ← get
      stopSignerServerProc curAfter
      set (none : Option SignerServerProc)
      return .error (1, "orb-signer closed unexpectedly")
    | some jv =>
      if let some errMsg := jv.fieldStr? "error" then
        let codeNat := (jv.fieldStr? "code").bind String.toNat? |>.getD 1
        return .error (codeNat.toUInt32, errMsg)
      return .ok jv

private def allShardPortsValid (rpcPort proxyPort : UInt16) (shardPorts : Array UInt16) : Bool :=
  shardPorts.all (fun p => p ≥ 1024 && p != rpcPort && p != proxyPort) &&
  (shardPorts.toList.eraseDups.length == shardPorts.size)

/-- Convert Unix epoch seconds to `YYYY-MM-DD` (UTC Howard Hinnant civil-from-days algorithm). -/
def formatUtcYmd (epochSecs : UInt64) : String :=
  let z : Int := Int.ofNat (epochSecs.toNat / 86400) + 719468
  let era : Int := (if z ≥ 0 then z else z - 146096) / 146097
  let doe : Nat := (z - era * 146097).toNat
  let yoe : Nat := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y : Int := Int.ofNat yoe + era * 400
  let doy : Nat := doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp : Nat := (5 * doy + 2) / 153
  let d : Nat := doy - (153 * mp + 2) / 5 + 1
  let m : Nat := if mp < 10 then mp + 3 else mp - 9
  let yr : Int := if m ≤ 2 then y + 1 else y
  let pad2 (n : Nat) : String := if n < 10 then s!"0{n}" else s!"{n}"
  s!"{yr}-{pad2 m}-{pad2 d}"

/-- Convert Unix epoch seconds to `YYYY-MM-DDTHH:MM:SSZ` (UTC). -/
def formatUtcIso8601 (epochSecs : UInt64) : String :=
  let ymd := formatUtcYmd epochSecs
  let dayRem := epochSecs.toNat % 86400
  let hh := dayRem / 3600
  let mm := (dayRem % 3600) / 60
  let ss := dayRem % 60
  let pad2 (n : Nat) : String := if n < 10 then s!"0{n}" else s!"{n}"
  s!"{ymd}T{pad2 hh}:{pad2 mm}:{pad2 ss}Z"

private def resolveOrbStateDir (st : LocaldState) : Option System.FilePath :=
  let raw := st.orbStateDir.trimAscii.toString
  if raw.isEmpty then none else some (System.FilePath.mk raw)

/-- Normalize supported desktop connection files at the RPC boundary without rewriting them.
    Keeps the optional `token`, `username` and `refresh_token` (`docs/specs/session-refresh.md`);
    a file without a token is a signed-out or expired connection that still names its endpoint. -/
private def canonicalDesktopConnection (value : JVal) : JVal := Id.run do
  let url? := ["api_url", "apiUrl", "endpoint"].findSome? fun f =>
    (value.fieldStr? f).filter (fun raw => !raw.trimAscii.isEmpty)
  let some url := url? | return value
  let mut fields : Array (String × JVal) := #[("api_url", .str url)]
  for f in ["token", "username", "refresh_token"] do
    if let some v := value.fieldStr? f then
      if !v.isEmpty then fields := fields.push (f, .str v)
  return .obj fields

/-- The connection as the webview sees it: the refresh credential never leaves `orb-locald`. -/
private def webviewConnection (value : JVal) : JVal :=
  (canonicalDesktopConnection value).removeField "refresh_token"

/-- The signed-out form of a saved connection: its endpoint and username, no credentials. -/
private def signedOutConnection (value : JVal) : JVal :=
  ((canonicalDesktopConnection value).removeField "token").removeField "refresh_token"

/-- `exp` of an `orb-jwt-v2:<user>:<role>:<epoch>:<exp>.<mac>` token, `0` if it has none. -/
def sessionTokenExpiry (token : String) : UInt64 :=
  match ((token.splitOn ".").head!.splitOn ":")[4]? with
  | some e => (e.toNat?.getD 0).toUInt64
  | none => 0

/-- Prefer the latest saved token for `apiUrl` over the one a caller captured earlier. -/
private def freshSessionToken (apiUrl tok : String) : IO String := do
  let (endpoint, latest) ← latestSessionRef.get
  return if !latest.isEmpty && !endpoint.isEmpty && endpoint == normalizeEndpointKey apiUrl then latest else tok

/-- Record a connection the daemon now holds (memory, generation and `latestSessionRef`). -/
private def noteConnection (stRef : IO.Ref LocaldState) (next : JVal) : IO Unit := do
  stRef.modify fun s => { s with connectionJson := next, connectionGeneration :=
    s.connectionGeneration + (if renderCompact s.connectionJson == renderCompact next then 0 else 1) }
  let c := canonicalDesktopConnection next
  latestSessionRef.set ((c.fieldStr? "api_url").map normalizeEndpointKey |>.getD "", (c.fieldStr? "token").getD "")

private def connectionFilePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "connection.json")

private def bindingsFilePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "local-bindings.json")

private def originsFilePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "local-origins.json")

private def uiPrefsFilePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "ui-prefs.json")

private def uiCacheDirPath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "ui-cache")

private def uiCacheSqlitePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "ui-cache.sqlite3")

private def uiDraftsSqlitePath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "ui-drafts.sqlite3")

private def maxUiCacheRawBytes : Nat := 8388608
private def hotUiCacheTranscripts : Nat := 32
private def maxUiCacheTranscripts : Nat := 250
private def maxUiSidebarScopes : Nat := 8
private def maxUiDraftRawBytes : Nat := 16777216
private def maxUiDraftEntries : Nat := 512

private def uiCacheSchemaSql : String :=
  "PRAGMA auto_vacuum = INCREMENTAL;" ++
  "CREATE TABLE IF NOT EXISTS ui_sidebar (scope_key TEXT PRIMARY KEY, saved_at INTEGER NOT NULL, payload_json TEXT NOT NULL);" ++
  "CREATE TABLE IF NOT EXISTS ui_transcript_raw (record_key TEXT PRIMARY KEY, saved_at INTEGER NOT NULL, tier TEXT NOT NULL DEFAULT 'hot', payload_json TEXT NOT NULL);" ++
  "CREATE INDEX IF NOT EXISTS idx_ui_transcript_raw_saved_at ON ui_transcript_raw(saved_at);" ++
  "CREATE TABLE IF NOT EXISTS ui_transcript_meta (record_key TEXT PRIMARY KEY, scope_key TEXT NOT NULL, mission_id TEXT NOT NULL, saved_at INTEGER NOT NULL, total_events INTEGER NOT NULL, head_json TEXT NOT NULL);" ++
  "CREATE INDEX IF NOT EXISTS idx_ui_transcript_meta_saved_at ON ui_transcript_meta(saved_at);" ++
  "CREATE TABLE IF NOT EXISTS ui_transcript_events (record_key TEXT NOT NULL, idx INTEGER NOT NULL, event_json TEXT NOT NULL, PRIMARY KEY(record_key, idx));"

private def uiDraftsSchemaSql : String :=
  "CREATE TABLE IF NOT EXISTS ui_drafts (scope_key TEXT PRIMARY KEY, updated_at INTEGER NOT NULL, value_json TEXT NOT NULL);" ++
  "CREATE INDEX IF NOT EXISTS idx_ui_drafts_updated_at ON ui_drafts(updated_at);"

private def ensurePrivateSqliteHandle
    (poolRef : IO.Ref (Array (String × OrbBin.Sqlite.SqliteDb)))
    (stateDir dbPath : System.FilePath)
    (ddl : String) : IO (Except String OrbBin.Sqlite.SqliteDb) := do
  try
    IO.FS.createDirAll stateDir
    discard <| OrbBin.PosixExt.chmod stateDir.toString 0o700
  catch _ => pure ()
  let dirSt ← OrbBin.PosixExt.statPath stateDir.toString
  if dirSt.isSymlink then
    return .error "State directory must not be a symlink"
  let dbPathStr := dbPath.toString
  let fileSt ← OrbBin.PosixExt.statPath dbPathStr
  if fileSt.exists_ && (fileSt.isSymlink || !fileSt.isReg) then
    return .error "SQLite database path must be a regular non-symlink file"
  for suf in #["-wal", "-shm"] do
    let sideSt ← OrbBin.PosixExt.statPath (dbPathStr ++ suf)
    if sideSt.exists_ && sideSt.isSymlink then
      return .error "SQLite WAL/SHM sidecar must not be a symlink"
  let pool ← poolRef.get
  if let some (_, db) := pool.find? (fun (p, _) => p == dbPathStr) then
    if fileSt.exists_ then
      return .ok db
    OrbBin.Sqlite.sqliteCloseRaw db.handle
    poolRef.modify (fun xs => xs.filter (fun (p, _) => p != dbPathStr))
  match ← OrbBin.Sqlite.openSqliteDb dbPathStr ddl with
  | .error e => return .error e
  | .ok db =>
    let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle
      "ALTER TABLE ui_transcript_raw ADD COLUMN tier TEXT NOT NULL DEFAULT 'hot';"
    -- Migrate pre-existing `auto_vacuum = 0` caches that accumulated ≥16 MiB and ≥50% free pages
    -- (e.g. from historical session-token scope churn) to `INCREMENTAL` once on open.
    if let (.ok avRows, .ok pcRows, .ok flRows) :=
        (← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle "PRAGMA auto_vacuum;" #[],
         ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle "PRAGMA page_count;" #[],
         ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle "PRAGMA freelist_count;" #[]) then
      let firstNat (rows : Array (Array String)) : Nat :=
        if rows.size ≥ 2 && rows[1]!.size ≥ 1 then rows[1]![0]!.trimAscii.toString.toNat?.getD 0 else 0
      let av := firstNat avRows
      let pc := firstNat pcRows
      let fl := firstNat flRows
      if av == 0 && fl > 4096 && fl * 2 ≥ pc then
        let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle "PRAGMA auto_vacuum = INCREMENTAL; VACUUM;"
    discard <| OrbBin.PosixExt.chmod dbPathStr 0o600
    for suf in #["-wal", "-shm"] do
      let side := dbPathStr ++ suf
      if (← System.FilePath.pathExists side) then
        discard <| OrbBin.PosixExt.chmod side 0o600
    poolRef.modify fun xs =>
      let trimmed := if xs.size ≥ 8 then xs.extract 1 xs.size else xs
      trimmed.push (dbPathStr, db)
    return .ok db

/-- Replace only the supplied suffix. A missing prefix is legitimate for a
    tail-only snapshot. Keep indices absolute and remove obsolete rows past
    the new end. One prepared statement per batch, no updates to equal rows.
    The caller holds the write transaction through the metadata update. -/
private def replaceTranscriptSlice (h : UInt64) (key scope mission head : String)
    (savedAt startIdx : Nat) (events : Array String) : IO (Except String Unit) := do
  let query := OrbBin.Sqlite.sqliteQueryRowsRaw h
  if let .error e ← query "DELETE FROM ui_transcript_raw WHERE record_key = ?1;" #[key] then
    return .error e
  let total := startIdx + events.size
  if let .error e ← query "DELETE FROM ui_transcript_events WHERE record_key = ?1 AND idx >= ?2;"
      #[key, toString total] then
    return .error e
  -- ?1 binds the common key. Each pair of anonymous parameters binds
  -- one index and payload, at most 257 parameters even on older SQLite.
  for offset in [0:events.size:128] do
    let count := min 128 (events.size - offset)
    let values := String.intercalate "," (List.replicate count "(?1,?,?)")
    let mut params := #[key]
    for i in [offset:offset + count] do
      params := (params.push (toString (startIdx + i))).push events[i]!
    if let .error e ← query
        ("INSERT INTO ui_transcript_events (record_key, idx, event_json) VALUES " ++ values ++
         " ON CONFLICT(record_key, idx) DO UPDATE SET event_json = excluded.event_json" ++
         " WHERE ui_transcript_events.event_json <> excluded.event_json;") params then
      return .error e
  if let .error e ← query
      ("INSERT INTO ui_transcript_meta (record_key, scope_key, mission_id, saved_at, total_events, head_json) " ++
       "VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT(record_key) DO UPDATE SET scope_key = excluded.scope_key, " ++
       "mission_id = excluded.mission_id, saved_at = excluded.saved_at, total_events = excluded.total_events, head_json = excluded.head_json;")
      #[key, scope, mission, toString savedAt, toString total, head] then
    return .error e
  return .ok ()

private def reconcileSqliteTranscripts (h : UInt64) : IO (Array String) := do
  let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw h
    "DELETE FROM ui_sidebar WHERE scope_key NOT IN (SELECT scope_key FROM ui_sidebar ORDER BY saved_at DESC, scope_key DESC LIMIT ?1);"
    #[s!"{maxUiSidebarScopes}"]
  let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw h
    "DELETE FROM ui_transcript_raw WHERE record_key NOT IN (SELECT record_key FROM ui_transcript_raw ORDER BY saved_at DESC, record_key DESC LIMIT ?1);"
    #[s!"{maxUiCacheTranscripts}"]
  let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw h
    "DELETE FROM ui_transcript_events WHERE record_key IN (SELECT record_key FROM ui_transcript_meta WHERE record_key NOT IN (SELECT record_key FROM ui_transcript_meta ORDER BY saved_at DESC, record_key DESC LIMIT ?1));"
    #[s!"{maxUiCacheTranscripts}"]
  let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw h
    "DELETE FROM ui_transcript_meta WHERE record_key NOT IN (SELECT record_key FROM ui_transcript_meta ORDER BY saved_at DESC, record_key DESC LIMIT ?1);"
    #[s!"{maxUiCacheTranscripts}"]
  let _ ← OrbBin.Sqlite.sqliteExecRaw h "PRAGMA incremental_vacuum(256);"
  match ← OrbBin.Sqlite.sqliteQueryRowsRaw h
      "SELECT record_key FROM ui_transcript_raw WHERE tier = 'hot' AND record_key NOT IN (SELECT record_key FROM ui_transcript_raw ORDER BY saved_at DESC, record_key DESC LIMIT ?1) ORDER BY saved_at ASC;"
      #[s!"{hotUiCacheTranscripts}"] with
  | .ok rows =>
    let mut keys : Array String := #[]
    for idx in [1:rows.size] do
      if rows[idx]!.size ≥ 1 then
        keys := keys.push rows[idx]![0]!
    return keys
  | .error _ => return #[]

private def evictExcessSqliteDrafts (h : UInt64) : IO Unit := do
  -- Never evict `thread:*` records (durable local message queues, receipts, tombstones,
  -- wake-stop fences, approved plans, and side-question transcripts); only bound
  -- disposable composer draft scopes (`scope_key NOT LIKE 'thread:%'`).
  let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw h
    "DELETE FROM ui_drafts WHERE scope_key NOT LIKE 'thread:%' AND scope_key NOT IN (SELECT scope_key FROM ui_drafts WHERE scope_key NOT LIKE 'thread:%' ORDER BY updated_at DESC, scope_key DESC LIMIT ?1);"
    #[s!"{maxUiDraftEntries}"]

private def isValidUiCacheKind (k : String) : Bool :=
  k == "sidebar" || k == "transcript"

/-- Resolve the active or requested `ChromeScopeState`, hydrating from `~/.orb/ui-cache.sqlite3`
    (`ui_sidebar`) when in-memory `nativeChrome` does not yet hold `requestedScope`. -/
private def resolveNativeChromeScope (stRef : IO.Ref LocaldState) (requestedScope : String) :
    IO OrbLocald.NativeChrome.ChromeScopeState := do
  let req := requestedScope.trimAscii.toString
  let st ← stRef.get
  let target := if req.isEmpty then st.nativeChrome.activeScope else req
  if !target.isEmpty then
    if let some existing := st.nativeChrome.scopes.find? (·.scope == target) then
      return existing
  let hydrated? : Option OrbLocald.NativeChrome.ChromeScopeState ← do
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
        | .error _ => pure none
        | .ok db =>
          let queryRes ←
            if !target.isEmpty then
              OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "SELECT scope_key, payload_json FROM ui_sidebar WHERE scope_key = ?1;" #[target]
            else
              OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "SELECT scope_key, payload_json FROM ui_sidebar ORDER BY saved_at DESC LIMIT 1;" #[]
          match queryRes with
          | .ok rows =>
            if rows.size ≥ 2 && rows[1]!.size ≥ 2 then
              pure (OrbLocald.NativeChrome.parsePersistedSidebarPayload? rows[1]![0]! rows[1]![1]!)
            else
              pure none
          | .error _ => pure none
    | _, _ => pure none
  match hydrated? with
  | some hyd =>
    stRef.modifyGet fun s =>
      let (resolved, nextHub) := s.nativeChrome.installHydratedScope hyd
      (resolved, { s with nativeChrome := nextHub })
  | none =>
    return { scope := target }

private def uiCacheEntryPath (dir : System.FilePath) (kind key : String) : System.FilePath :=
  let digest := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes key.toUTF8)
  dir / s!"{kind}-{digest}.cache"

private def parseUiCacheFile? (raw : String) (expectedKeyHex : String) : Option (Nat × String) :=
  match raw.splitOn "\n" with
  | tsStr :: rest0 =>
    let tsParts := tsStr.trimAscii.toString.splitOn ":"
    let savedAt := (tsParts[0]?.bind (·.toNat?)).getD 0
    match rest0 with
    | keyHex :: rest =>
      if keyHex != expectedKeyHex then none
      else
        let payload := String.intercalate "\n" rest
        if payload.isEmpty then none else some (savedAt, payload)
    | _ => none
  | _ => none

private def hexNibble? (c : Char) : Option UInt8 :=
  let n := c.toNat
  if '0'.toNat ≤ n && n ≤ '9'.toNat then some (UInt8.ofNat (n - '0'.toNat))
  else if 'a'.toNat ≤ n && n ≤ 'f'.toNat then some (UInt8.ofNat (10 + n - 'a'.toNat))
  else if 'A'.toNat ≤ n && n ≤ 'F'.toNat then some (UInt8.ofNat (10 + n - 'A'.toNat))
  else none

private def decodeHexUtf8? (hex : String) : Option String := Id.run do
  let cs := hex.trimAscii.toString.toList.toArray
  if cs.size == 0 || cs.size % 2 != 0 then return none
  let mut out := ByteArray.emptyWithCapacity (cs.size / 2)
  let mut i := 0
  while i + 1 < cs.size do
    match hexNibble? cs[i]!, hexNibble? cs[i + 1]! with
    | some hi, some lo =>
      out := out.push ((hi <<< 4) ||| lo)
      i := i + 2
    | _, _ => return none
  String.fromUTF8? out

private def readUiCacheMeta (path : System.FilePath) : IO (Nat × String × String) := do
  let st ← OrbBin.PosixExt.statPath path.toString
  if !st.exists_ || st.isSymlink || !st.isReg then return (0, "warm", "")
  try
    let h ← IO.FS.Handle.mk path .read
    let line1 ← h.getLine
    let line2 ← h.getLine
    let tsParts := line1.trimAscii.toString.splitOn ":"
    let ts := (tsParts[0]?.bind (·.toNat?)).getD 0
    let tier := match tsParts[1]? with
      | some "warm" => "warm"
      | _ => "hot"
    let key := (decodeHexUtf8? line2).getD ""
    return (ts, tier, key)
  catch _ =>
    return (0, "warm", "")

/-- Evict transcripts beyond `maxUiCacheTranscripts` (`250`) and return keys of any
    persisted hot records outside the newest `hotUiCacheTranscripts` (`32`) so the
    renderer can compact and write back their warm-tier spine digests across restarts. -/
private def reconcileUiCacheTranscripts (dir : System.FilePath) : IO (Array String) := do
  let entries ← try dir.readDir catch _ => pure #[]
  let txEntries := entries.filter fun e =>
    e.fileName.startsWith "transcript-" && e.fileName.endsWith ".cache"
  if txEntries.size ≤ hotUiCacheTranscripts then return #[]
  let mut stamped : Array (Nat × String × String × System.FilePath) := Array.mkEmpty txEntries.size
  for e in txEntries do
    let (ts, tier, key) ← readUiCacheMeta e.path
    stamped := stamped.push (ts, tier, key, e.path)
  let sorted := stamped.qsort (fun a b => a.1 < b.1)
  let dropCount := if sorted.size > maxUiCacheTranscripts then sorted.size - maxUiCacheTranscripts else 0
  for i in [0:dropCount] do
    if h : i < sorted.size then
      try IO.FS.removeFile sorted[i].2.2.2 catch _ => pure ()
  let warmEnd := if sorted.size > hotUiCacheTranscripts then sorted.size - hotUiCacheTranscripts else 0
  let mut demoteKeys : Array String := #[]
  for i in [dropCount:warmEnd] do
    if h : i < sorted.size then
      let (_, tier, key, _) := sorted[i]
      if tier == "hot" && !key.isEmpty then
        demoteKeys := demoteKeys.push key
  return demoteKeys

private def isAllowedUiPrefKey (k : String) : Bool :=
  !k.isEmpty && k.utf8ByteSize ≤ 512 &&
  (k == "orb-theme" || k.startsWith "orb." || k.startsWith "orb:") &&
  k != "orb.jwt" &&
  k != "orb.apiUrl" &&
  k != "orb.selectedConversation" &&
  k != "orb.recentPages" &&
  k != "orb.githubOAuthPending" &&
  k != "orb.projectedMove" &&
  k != "orb.localFailures" &&
  k != "orb.localFolderSeed" &&
  k != "orb.desktopPrefsMigrated.v1" &&
  !k.startsWith "orb.projectColorSync:" &&
  !k.startsWith "orb.catalog:" &&
  !k.startsWith "orb.software.inventory." &&
  !k.startsWith "orb.inbox." &&
  !k.startsWith "orb:inbox-digest:" &&
  !k.startsWith "orb.native.answered:" &&
  !k.startsWith "orb.turn-started:" &&
  (!k.startsWith "orb.btw:" || k.endsWith ",\"settings:btw\"]" || k.endsWith ",\"settings:inbox\"]")

private def acquireUiPrefsFlock (lockPath : String) : IO (Option Int32) := do
  for _ in [0:200] do
    let rc ← OrbBin.PosixExt.flockExclusiveNb lockPath
    if rc != 0xFFFFFFFF && rc != 0xFFFFFFFE then
      return some (Int32.ofBitVec (BitVec.ofNat 32 rc.toNat))
    if rc == 0xFFFFFFFF then
      return none
    IO.sleep 5
  return none

private def withUiPrefsLock (path? : Option System.FilePath) (act : IO (Except String JVal)) : IO (Except String JVal) :=
  uiPrefsMutex.atomically do
    match path? with
    | none => act
    | some path =>
      if let some dir := path.parent then
        try
          IO.FS.createDirAll dir
          discard <| OrbBin.PosixExt.chmod dir.toString 0o700
        catch _ => pure ()
      let lockPath := path.toString ++ ".lock"
      let lockSt ← OrbBin.PosixExt.statPath lockPath
      if lockSt.isSymlink then
        return .error "UI preferences lock must not be a symlink"
      let some lockFd ← acquireUiPrefsFlock lockPath
        | return .error "Cannot acquire UI preferences lock"
      try
        act
      finally
        OrbBin.PosixExt.closeFdRaw lockFd

/-- `desktop_session_refresh` (`docs/specs/session-refresh.md`): renew the saved session with
    its refresh credential, one renewal at a time. Returns `{api_url, token, expires_at}`;
    the saved token when another caller already replaced `token`; `{expired: true, api_url}`
    when Core refused the credential (the endpoint and username stay saved, the credentials
    are dropped); `{renewable: false}` when no refresh credential is saved; or an error when
    Core could not be reached (nothing changes). The refresh
    credential never leaves `orb-locald`, and errors never quote a credential. -/
def refreshDesktopSession (stRef : IO.Ref LocaldState) (apiUrl token : String)
    (post : String → JVal → IO (Except String (Nat × ByteArray))) : IO (Except String JVal) :=
  sessionRefreshMutex.atomically do
    let path? := connectionFilePath? (← stRef.get)
    let mut current := (← stRef.get).connectionJson
    if let some path := path? then
      if (← path.pathExists) then
        match OrbBin.Json.parse (← IO.FS.readFile path) with
        | .ok saved => current := saved
        | .error _ => return .error "Invalid saved connection"
    let saved := canonicalDesktopConnection current
    let some url := saved.fieldStr? "api_url" | return .error "No saved connection"
    if normalizeEndpointKey url != normalizeEndpointKey apiUrl then return .error "Connection changed"
    let grant (tok : String) (exp : UInt64) : JVal :=
      .obj #[("api_url", .str url), ("token", .str tok), ("expires_at", JVal.uint64 exp)]
    let savedTok := (saved.fieldStr? "token").getD ""
    if !savedTok.isEmpty && savedTok != token then
      return .ok (grant savedTok (sessionTokenExpiry savedTok))
    -- Signed in before Core issued refresh credentials (or already signed out): nothing to renew.
    let some rt := saved.fieldStr? "refresh_token" | return .ok (.obj #[("renewable", .bool false)])
    let write (next : JVal) : IO (Except String JVal) := withUiPrefsLock path? do
      if let some path := path? then
        if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 path (renderCompact next ++ "\n").toUTF8 then
          return .error e
      noteConnection stRef next
      return .ok .null
    match ← post "/api/auth/refresh" (.obj #[("refresh_token", .str rt)]) with
    | .error e => return .error s!"Could not reach Core to renew the session ({e})"
    | .ok (status, body) =>
      if status == 401 then
        if let .error e ← write (signedOutConnection saved) then return .error e
        return .ok (.obj #[("expired", .bool true), ("api_url", .str url)])
      if !(200 ≤ status && status < 300) then return .error s!"Core could not renew the session ({status})"
      let some jv := (parseBytes body).toOption | return .error "Core sent an unreadable session"
      let some nextTok := (jv.fieldStr? "token").filter (·.startsWith "orb-jwt-v2:")
        | return .error "Core sent no session token"
      let some nextRt := (jv.fieldStr? "refresh_token").filter (·.startsWith "orb-rt-v1_")
        | return .error "Core sent no refresh credential"
      let username := ((jv.field? "user").bind (·.fieldStr? "username")).orElse (fun _ => saved.fieldStr? "username")
      let mut next : JVal := .obj #[("api_url", .str url), ("token", .str nextTok), ("refresh_token", .str nextRt)]
      if let some u := username then next := next.setField "username" (.str u)
      if let .error e ← write next then return .error e
      return .ok (grant nextTok ((jv.fieldUInt64? "expires_at").getD (sessionTokenExpiry nextTok)))

private def canonicalUiPrefs (kvs : Array (String × JVal)) : JVal × String :=
  let filtered := kvs.foldl (init := (#[] : Array (String × JVal))) fun acc (k, v) =>
    match v.asStr? with
    | some s =>
      if isAllowedUiPrefKey k && s.utf8ByteSize ≤ 65536 then
        let rest := acc.filter (fun (ek, _) => ek != k)
        rest.push (k, .str s)
      else acc
    | none => acc
  let sorted := filtered.qsort (fun a b => a.1 < b.1)
  let obj := JVal.obj sorted
  let canon := renderCompact obj
  let rev := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes canon.toUTF8)
  (obj, rev)

private def readUiPrefsFromDisk (path? : Option System.FilePath) : IO (Except String (JVal × String × Bool)) := do
  match path? with
  | none =>
    let (obj, rev) := canonicalUiPrefs #[]
    return .ok (obj, rev, false)
  | some path =>
    let st ← OrbBin.PosixExt.statPath path.toString
    if !st.exists_ then
      let (obj, rev) := canonicalUiPrefs #[]
      return .ok (obj, rev, false)
    if st.isSymlink || !st.isReg then
      return .error "Invalid saved UI preferences path"
    try
      let raw ← IO.FS.readFile path
      match OrbBin.Json.parse raw.trimAscii.toString with
      | .ok (.obj kvs) =>
        let (obj, rev) := canonicalUiPrefs kvs
        return .ok (obj, rev, true)
      | _ => return .error "Invalid saved UI preferences"
    catch _ =>
      return .error "Cannot read saved UI preferences"

private def logsDirPath? (st : LocaldState) : Option System.FilePath :=
  (resolveOrbStateDir st).map (· / "logs")

def ensurePersistedBindingsLoaded (stRef : IO.Ref LocaldState) (forceReload : Bool := false) : IO Unit := do
  let st ← stRef.get
  if st.bindingsLoaded && !forceReload then return ()
  match bindingsFilePath? st with
  | none =>
    stRef.modify fun s => { s with bindingsLoaded := true }
  | some path =>
    if !(← path.pathExists) then
      stRef.modify fun s => { s with bindingsLoaded := true }
    else
      try
        let raw ← IO.FS.readFile path
        match OrbBin.Json.parse raw.trimAscii.toString with
        | .ok jv =>
          let homeOv? := if st.homeDir.trimAscii.toString.isEmpty then none else some st.homeDir.trimAscii.toString
          let (defModel?, provNames, cfgModels) ← OrbBin.ClaudeControl.readLocalOpenCodeConfigInfo homeOv?
          let provIds := provNames.map Prod.fst
          let diskRev := (jv.fieldNat? "revision").getD 0
          let rawEntries : Array (String × JVal) :=
            match jv.field? "bindings" with
            | some (.obj kvs) => kvs
            | _ =>
              match jv with
              | .obj kvs => kvs.filter (fun (k, _) => k != "revision" && k != "bindings")
              | _ => #[]
          let mut repairedAny := false
          let mut diskEntries : Array (String × JVal) := Array.mkEmpty rawEntries.size
          for (k, v) in rawEntries do
            if v.fieldStr? "harness" == some "opencode" then
              if let some m := v.fieldStr? "model" then
                let resolved := (OrbBin.ClaudeControl.resolveOpenCodeModelForLocal (some m) defModel? provIds cfgModels).getD m
                if resolved != m then
                  repairedAny := true
                  diskEntries := diskEntries.push (k, JVal.setField v "model" (.str resolved))
                else
                  diskEntries := diskEntries.push (k, v)
              else
                diskEntries := diskEntries.push (k, v)
            else
              diskEntries := diskEntries.push (k, v)
          let stLoaded ← stRef.modifyGet fun s =>
            if s.bindingsLoaded && !forceReload then (none, s)
            else
              let diskNewer := diskRev > s.bindingsRevision
              let (merged, mergedChanged) := diskEntries.foldl (fun (acc, ch) (k, v) =>
                match acc.findIdx? (fun (ek, _) => ek == k) with
                | none => (acc.push (k, v), true)
                | some idx =>
                  if diskNewer && renderCompact acc[idx]!.2 != renderCompact v then
                    (acc.set! idx (k, v), true)
                  else
                    (acc, ch)) (s.bindingsEntries, false)
              let baseRev := max s.bindingsRevision (max diskRev merged.size)
              let rev :=
                if repairedAny then baseRev + 1
                else if mergedChanged && baseRev == s.bindingsRevision then s.bindingsRevision + 1
                else baseRev
              let s1 := { s with bindingsLoaded := true, bindingsRevision := rev, bindingsEntries := merged }
              let s2 :=
                if s.bindingsLoaded && mergedChanged then
                  s1.publishChannelEvent "local_bindings" s1.bindingsSnapshotJson
                else s1
              (if repairedAny then some s2 else none, s2)
          if let some stToSave := stLoaded then
            let payload := (renderCompact stToSave.bindingsSnapshotJson ++ "\n").toUTF8
            discard <| OrbBin.PosixExt.writeAtomicPrivate0600 path payload
        | .error _ =>
          stRef.modify fun s => { s with bindingsLoaded := true }
      catch _ =>
        stRef.modify fun s => { s with bindingsLoaded := true }

private def persistBindingsSnapshot (st : LocaldState) : IO Unit := do
  if let some path := bindingsFilePath? st then
    let payload := (renderCompact st.bindingsSnapshotJson ++ "\n").toUTF8
    discard <| OrbBin.PosixExt.writeAtomicPrivate0600 path payload

private def persistOriginsSnapshot (st : LocaldState) : IO Unit := do
  if let some path := originsFilePath? st then
    let arr := st.localOrigins.map LocalOriginEntry.toMissionJson
    let payload := (renderCompact (.arr arr) ++ "\n").toUTF8
    discard <| OrbBin.PosixExt.writeAtomicPrivate0600 path payload

private def toLocalRunSummary (rs : OrbBin.ClaudeControl.LocalRunState) : LocalRunSummary :=
  { done := rs.done
    stopping := rs.stopping
    exitCode? := rs.exitCode?
    hasError := rs.error?.isSome }

private def mkReattachedRunCallbacks (stRef : IO.Ref LocaldState) (targetMissionId : String) :
    OrbBin.ClaudeControl.HarnessCallbacks := {
  onOutputEvent := fun ev => do
    stRef.modify fun s => s.publishChannelEvent "local_agents" ev (some targetMissionId)
    notifySseWakeups
  onTurnFinished := fun finalRs => do
    let finIso := formatUtcIso8601 (← OrbBin.PosixExt.nowEpoch)
    let termStatus := terminalStatusForRunSummary (toLocalRunSummary finalRs)
    let cleanTurnErr := finalRs.error?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    let (stFin, bindChangedFin) ← stRef.modifyGet fun (s : LocaldState) =>
      let nextOrigins := s.localOrigins.map fun row =>
        if row.id == targetMissionId then
          let nextHist :=
            if finalRs.text.trimAscii.toString.isEmpty then row.history
            else row.history.push (.obj #[("role", .str "assistant"), ("content", .str finalRs.text)])
          { row with
            localRunActive := false
            syncSeq := if row.localSyncPending then row.syncSeq + 1 else row.syncSeq
            syncText := if row.localSyncPending then finalRs.text else row.syncText
            statusMessage := if termStatus == "failed" then cleanTurnErr else none
            status := termStatus
            updatedAt := finIso
            history := nextHist }
        else row
      let (nextBinds, bChanged) :=
        match finalRs.sessionId? with
        | none => (s.bindingsEntries, false)
        | some sid =>
          let updated := s.bindingsEntries.map fun (bk, (bv : JVal)) =>
            if bk == targetMissionId then (bk, JVal.setField bv "sessionId" (.str sid)) else (bk, bv)
          (updated, s.bindingsEntries.any (fun (bk, _) => bk == targetMissionId))
      let sBase := ({ s with localOrigins := nextOrigins, bindingsEntries := nextBinds }).enqueueNamedEvent
        "orb-local-origins-changed" (.obj #[("id", .str targetMissionId)])
      let s' :=
        if bChanged then
          let nextRev := sBase.bindingsRevision + 1
          let nextSnap : JVal := .obj #[("revision", JVal.nat nextRev), ("bindings", .obj nextBinds)]
          ({ sBase with bindingsRevision := nextRev }).publishChannelEvent "local_bindings" nextSnap
        else
          sBase
      ((s', bChanged), s')
    persistOriginsSnapshot stFin
    if bindChangedFin then persistBindingsSnapshot stFin
    notifySseWakeups
    unless (← reattachedSettleHookInstalled.get) do
      IO.eprintln "[orb-locald] reattached-run settle hook not installed: call installReattachedSettleHook at startup"
    let settleFn ← reattachedSettleHookRef.get
    discard <| IO.asTask (settleFn stRef targetMissionId finalRs termStatus)
}

def ensureWarmManager (stRef : IO.Ref LocaldState) : IO OrbBin.ClaudeControl.WarmHarnessManager := do
  let cur ← stRef.get
  let mgr ← match cur.warmMgr? with
    | some m => pure m
    | none =>
      let spoolDir? := (resolveOrbStateDir cur).map (· / "local-runs")
      let fresh ← OrbBin.ClaudeControl.newWarmHarnessManager spoolDir?
      stRef.modifyGet fun s =>
        match s.warmMgr? with
        | some existing => (existing, s)
        | none => (fresh, { s with warmMgr? := some fresh })
  OrbBin.ClaudeControl.ensurePersistedRunsReattached mgr (mkReattachedRunCallbacks stRef)
  return mgr

def ensurePersistedOriginsLoaded (stRef : IO.Ref LocaldState) : IO Unit := do
  let st ← stRef.get
  if st.originsLoaded then return ()
  match originsFilePath? st with
  | none =>
    stRef.modify fun s => { s with originsLoaded := true }
  | some path =>
    if !(← path.pathExists) then
      stRef.modify fun s => { s with originsLoaded := true }
    else
      try
        let raw ← IO.FS.readFile path
        match OrbBin.Json.parse raw.trimAscii.toString with
        | .ok (.arr xs) =>
          let homeOv? := if st.homeDir.trimAscii.toString.isEmpty then none else some st.homeDir.trimAscii.toString
          let (defModel?, provNames, cfgModels) ← OrbBin.ClaudeControl.readLocalOpenCodeConfigInfo homeOv?
          let provIds := provNames.map Prod.fst
          let mut repairedAny := false
          let rawParsed := xs.filterMap LocalOriginEntry.fromMissionJson?
          let hasActivePersisted := rawParsed.any (fun r => r.localRunActive || isLiveOriginStatus r.status)
          let mgr? ← if hasActivePersisted then pure (some (← ensureWarmManager stRef)) else pure none
          let mut parsed : Array LocalOriginEntry := Array.mkEmpty rawParsed.size
          for row0 in rawParsed do
            let mut row := row0
            if row.backend == "opencode" then
              if let some m := row.modelOverride then
                let resolved := (OrbBin.ClaudeControl.resolveOpenCodeModelForLocal (some m) defModel? provIds cfgModels).getD m
                if resolved != m then
                  repairedAny := true
                  row := { row with modelOverride := some resolved }
            let liveRun? ←
              if row.localRunActive || isLiveOriginStatus row.status then
                match mgr? with
                | some mgr =>
                  pure ((← OrbBin.ClaudeControl.getRunState? mgr row.id).map toLocalRunSummary)
                | none => pure none
              else
                pure none
            let (nextStatus, nextLocalRunActive, bootRepaired) :=
              reconcileOriginOnBoot row.status row.localRunActive liveRun?
            if bootRepaired then
              repairedAny := true
              row := { row with localRunActive := nextLocalRunActive, status := nextStatus }
            parsed := parsed.push row
          let stLoaded ← stRef.modifyGet fun s =>
            if s.originsLoaded then (none, s)
            else
              let merged := parsed.foldl (fun acc row =>
                if acc.any (fun r => r.id == row.id) then acc else acc.push row) s.localOrigins
              let s' := { s with originsLoaded := true, localOrigins := merged }
              (if repairedAny then some s' else none, s')
          if let some stToSave := stLoaded then
            let arr := stToSave.localOrigins.map LocalOriginEntry.toMissionJson
            let payload := (renderCompact (.arr arr) ++ "\n").toUTF8
            discard <| OrbBin.PosixExt.writeAtomicPrivate0600 path payload
        | _ =>
          stRef.modify fun s => { s with originsLoaded := true }
      catch _ =>
        stRef.modify fun s => { s with originsLoaded := true }

private def isSafeHttpUrl (raw : String) : Bool :=
  let u := raw.trimAscii.toString
  (u.startsWith "https://" || u.startsWith "http://") &&
  !(u.toList.any (fun c => c.toNat ≤ 0x20 || c.toNat == 0x7F))

private def isSafeBasename (raw : String) : Bool :=
  let n := raw.trimAscii.toString
  !n.isEmpty && n != "." && n != ".." &&
  !(n.toList.any (fun c => c == '/' || c == '\\' || c.toNat < 0x20 || c.toNat == 0x7F))

private def resolveExecutableInPath? (name : String) (fallbacks : Array String := #[]) : IO (Option String) := do
  let pathEnv := (← IO.getEnv "PATH").getD ""
  for dir in pathEnv.splitOn ":" do
    let d := dir.trimAscii.toString
    if !d.isEmpty then
      let cand := (System.FilePath.mk d / name).toString
      if (← System.FilePath.pathExists cand) then
        return some cand
  for fb in fallbacks do
    if (← System.FilePath.pathExists fb) then
      return some fb
  return none

private def runCommandUnit (prog : String) (args : Array String) : IO (Except String Unit) := do
  try
    let child ← IO.Process.spawn {
      cmd := prog
      args := args
      stdin := .null
      stdout := .null
      stderr := .piped
    }
    let err ← child.stderr.readToEnd
    let code ← child.wait
    if code == 0 then return .ok ()
    else
      let detail := err.trimAscii.toString
      return .error (if detail.isEmpty then s!"{prog} exited {code}" else detail)
  catch e =>
    return .error (toString e)

/-- Encode an absolute POSIX path into an RFC 8089 `file://` URI (percent-encoding commas, spaces, and non-ASCII bytes so `dbus-send` `array:string:` never splits on `,`). -/
def filePathToUri (absPath : String) : String := Id.run do
  let hexDigit (n : UInt8) : Char :=
    let v := (n &&& 0x0F).toNat
    if v < 10 then Char.ofNat ('0'.toNat + v) else Char.ofNat ('A'.toNat + (v - 10))
  let mut out := "file://"
  for b in absPath.toUTF8 do
    let isUnreservedOrSlash :=
      (b ≥ 0x41 && b ≤ 0x5A) || (b ≥ 0x61 && b ≤ 0x7A) || (b ≥ 0x30 && b ≤ 0x39) ||
      b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E || b == 0x2F
    if isUnreservedOrSlash then
      out := out.push (Char.ofNat b.toNat)
    else
      out := ((out.push '%').push (hexDigit (b >>> 4))).push (hexDigit b)
  return out

private def hexNibbleVal? (b : UInt8) : Option UInt8 :=
  if b ≥ 0x30 && b ≤ 0x39 then some (b - 0x30)
  else if b ≥ 0x41 && b ≤ 0x46 then some (b - 0x41 + 10)
  else if b ≥ 0x61 && b ≤ 0x66 then some (b - 0x61 + 10)
  else none

private def percentDecodeNoNul? (s : String) : Option ByteArray := Id.run do
  let src := s.toUTF8
  let mut out := ByteArray.emptyWithCapacity src.size
  let mut i : Nat := 0
  while i < src.size do
    let b := src.get! i
    if b == 0 then return none
    if b == 0x25 then
      if i + 2 ≥ src.size then return none
      let some hi := hexNibbleVal? (src.get! (i + 1)) | return none
      let some lo := hexNibbleVal? (src.get! (i + 2)) | return none
      let dec := (hi <<< 4) ||| lo
      if dec == 0 then return none
      out := out.push dec
      i := i + 3
    else
      out := out.push b
      i := i + 1
  return some out

/-- Decode an RFC 8089 `file:///...` or `file://localhost/...` URI into an absolute POSIX path. -/
def fileUriToPath? (uri : String) : Option String := do
  let trimmed := uri.trimAscii.toString
  if !trimmed.startsWith "file://" then none
  let afterScheme := (trimmed.drop 7).toString
  let rawPath ←
    if afterScheme.startsWith "/" then some afterScheme
    else if afterScheme.startsWith "localhost/" then some (afterScheme.drop 9).toString
    else none
  let bytes ← percentDecodeNoNul? rawPath
  let decoded ← String.fromUTF8? bytes
  if !decoded.startsWith "/" then none
  let clean := OrbBin.PosixExt.stripTrailingSlash decoded
  some (if clean.isEmpty then "/" else clean)

/-! ### Minimal Session D-Bus Wire Client for `org.freedesktop.portal.FileChooser` -/

def dbusAlignUp (n align : Nat) : Nat :=
  if align ≤ 1 then n
  else
    let r := n % align
    if r == 0 then n else n + (align - r)

def dbusPadTo (b : ByteArray) (align : Nat) : ByteArray := Id.run do
  let target := dbusAlignUp b.size align
  let mut out := b
  while out.size < target do
    out := out.push 0
  return out

def dbusPushU32LE (b : ByteArray) (v : UInt32) : ByteArray :=
  let b1 := b.push (v &&& 0xFF).toUInt8
  let b2 := b1.push ((v >>> 8) &&& 0xFF).toUInt8
  let b3 := b2.push ((v >>> 16) &&& 0xFF).toUInt8
  b3.push ((v >>> 24) &&& 0xFF).toUInt8

def dbusReadU32 (b : ByteArray) (isBE : Bool) (off : Nat) : UInt32 :=
  if off + 4 > b.size then 0
  else if isBE then
    ((b.get! off).toUInt32 <<< 24) |||
    ((b.get! (off + 1)).toUInt32 <<< 16) |||
    ((b.get! (off + 2)).toUInt32 <<< 8) |||
    (b.get! (off + 3)).toUInt32
  else
    (b.get! off).toUInt32 |||
    ((b.get! (off + 1)).toUInt32 <<< 8) |||
    ((b.get! (off + 2)).toUInt32 <<< 16) |||
    ((b.get! (off + 3)).toUInt32 <<< 24)

def dbusPushString (b : ByteArray) (s : String) : ByteArray :=
  let bs := s.toUTF8
  let b1 := dbusPushU32LE (dbusPadTo b 4) bs.size.toUInt32
  (b1 ++ bs).push 0

def dbusPushSig (b : ByteArray) (sig : String) : ByteArray :=
  let bs := sig.toUTF8
  ((b.push bs.size.toUInt8) ++ bs).push 0

inductive DbusHdrVal where
  | str (s : String)
  | objPath (o : String)
  | sig (g : String)
  | u32 (v : UInt32)
  deriving Repr, Inhabited

inductive DbusOptVal where
  | str (s : String)
  | bool (v : Bool)
  | cstrBytes (path : String)
  deriving Repr, Inhabited

def buildDbusMessage (msgType : UInt8) (serial : UInt32)
    (fields : Array (UInt8 × DbusHdrVal)) (body : ByteArray := ByteArray.empty) : ByteArray := Id.run do
  let mut fbuf := ByteArray.empty
  let mut first := true
  for (code, hv) in fields do
    if !first then
      fbuf := dbusPadTo fbuf 8
    first := false
    fbuf := fbuf.push code
    match hv with
    | DbusHdrVal.str s =>
      fbuf := dbusPushSig fbuf "s"
      fbuf := dbusPushString fbuf s
    | DbusHdrVal.objPath o =>
      fbuf := dbusPushSig fbuf "o"
      fbuf := dbusPushString fbuf o
    | DbusHdrVal.sig g =>
      fbuf := dbusPushSig fbuf "g"
      fbuf := dbusPushSig fbuf g
    | DbusHdrVal.u32 v =>
      fbuf := dbusPushSig fbuf "u"
      fbuf := dbusPushU32LE (dbusPadTo fbuf 4) v
  let hdr0 := ByteArray.mk #['l'.toUInt8, msgType, 0, 1]
  let hdr1 := dbusPushU32LE hdr0 body.size.toUInt32
  let hdr2 := dbusPushU32LE hdr1 serial
  let hdr3 := dbusPushU32LE hdr2 fbuf.size.toUInt32
  (dbusPadTo (hdr3 ++ fbuf) 8) ++ body

def buildPortalOpenFileBody (title : String) (opts : Array (String × DbusOptVal)) : ByteArray := Id.run do
  let head := dbusPushString (dbusPushString ByteArray.empty "") title
  let mut elems := ByteArray.empty
  let mut first := true
  for (k, ov) in opts do
    if !first then
      elems := dbusPadTo elems 8
    first := false
    elems := dbusPushString elems k
    match ov with
    | DbusOptVal.str s =>
      elems := dbusPushSig elems "s"
      elems := dbusPushString elems s
    | DbusOptVal.bool v =>
      elems := dbusPushSig elems "b"
      elems := dbusPushU32LE (dbusPadTo elems 4) (if v then 1 else 0)
    | DbusOptVal.cstrBytes p =>
      elems := dbusPushSig elems "ay"
      let raw := p.toUTF8.push 0
      elems := (dbusPushU32LE (dbusPadTo elems 4) raw.size.toUInt32) ++ raw
  let withLen := dbusPushU32LE (dbusPadTo head 4) elems.size.toUInt32
  (dbusPadTo withLen 8) ++ elems

private partial def dbusSplitSingleType (sig : Array Char) (si : Nat) : Option Nat :=
  if h : si < sig.size then
    let c := sig[si]
    if c == 'y' || c == 'b' || c == 'n' || c == 'q' || c == 'i' || c == 'u' ||
       c == 'x' || c == 't' || c == 'd' || c == 'h' || c == 's' || c == 'o' ||
       c == 'g' || c == 'v' then
      some (si + 1)
    else if c == 'a' then
      dbusSplitSingleType sig (si + 1)
    else if c == '(' then
      Id.run do
        let mut depth : Nat := 1
        let mut j : Nat := si + 1
        while j < sig.size && depth > 0 do
          let cj := sig[j]!
          if cj == '(' then depth := depth + 1
          else if cj == ')' then depth := depth - 1
          j := j + 1
        return if depth == 0 then some j else none
    else if c == '{' then
      Id.run do
        let mut depth : Nat := 1
        let mut j : Nat := si + 1
        while j < sig.size && depth > 0 do
          let cj := sig[j]!
          if cj == '{' then depth := depth + 1
          else if cj == '}' then depth := depth - 1
          j := j + 1
        return if depth == 0 then some j else none
    else none
  else none

private def dbusTypeAlign (sig : Array Char) (si : Nat) : Nat :=
  if h : si < sig.size then
    match sig[si] with
    | 'n' | 'q' => 2
    | 'b' | 'i' | 'u' | 'h' | 's' | 'o' | 'a' => 4
    | 'x' | 't' | 'd' | '(' | '{' => 8
    | _ => 1
  else 1

private def dbusSkipValue (fuel : Nat) (buf : ByteArray) (isBE : Bool) (limit : Nat)
    (off : Nat) (sig : Array Char) (si se : Nat) : Option Nat :=
  match fuel with
  | 0 => none
  | fuel' + 1 =>
    if si ≥ se || se > sig.size || limit > buf.size then none
    else
      let p := dbusAlignUp off (dbusTypeAlign sig si)
      if p > limit then none
      else
        match sig[si]! with
        | 'y' => if p + 1 ≤ limit then some (p + 1) else none
        | 'n' | 'q' => if p + 2 ≤ limit then some (p + 2) else none
        | 'b' | 'i' | 'u' | 'h' => if p + 4 ≤ limit then some (p + 4) else none
        | 'x' | 't' | 'd' => if p + 8 ≤ limit then some (p + 8) else none
        | 's' | 'o' =>
          if p + 4 > limit then none
          else
            let sLen := (dbusReadU32 buf isBE p).toNat
            let after := p + 4 + sLen + 1
            if after ≤ limit then some after else none
        | 'g' =>
          if p + 1 > limit then none
          else
            let gLen := (buf.get! p).toNat
            let after := p + 1 + gLen + 1
            if after ≤ limit then some after else none
        | 'v' =>
          if p + 1 > limit then none
          else
            let gLen := (buf.get! p).toNat
            let valOff := p + 1 + gLen + 1
            if valOff > limit then none
            else
              match String.fromUTF8? (buf.extract (p + 1) (p + 1 + gLen)) with
              | none => none
              | some vs =>
                let vsig := vs.toList.toArray
                match dbusSplitSingleType vsig 0 with
                | some vse =>
                  if vse == vsig.size then dbusSkipValue fuel' buf isBE limit valOff vsig 0 vse
                  else none
                | none => none
        | 'a' =>
          if si + 1 ≥ se || p + 4 > limit then none
          else
            let arrBytes := (dbusReadU32 buf isBE p).toNat
            let elemStart := dbusAlignUp (p + 4) (dbusTypeAlign sig (si + 1))
            let after := elemStart + arrBytes
            if after ≤ limit then some after else none
        | '(' | '{' => Id.run do
          let mut curSi := si + 1
          let mut curOff := p
          while curSi + 1 < se do
            let some nextSi := dbusSplitSingleType sig curSi | return none
            let some nextOff := dbusSkipValue fuel' buf isBE limit curOff sig curSi nextSi | return none
            curSi := nextSi
            curOff := nextOff
          return if curSi + 1 == se then some curOff else none
        | _ => none

private def dbusReadStringAt? (buf : ByteArray) (isBE : Bool) (limit off : Nat) : Option (String × Nat) :=
  let p := dbusAlignUp off 4
  if limit > buf.size || p + 4 > limit then none
  else
    let sLen := (dbusReadU32 buf isBE p).toNat
    let after := p + 4 + sLen + 1
    if after > limit then none
    else
      match String.fromUTF8? (buf.extract (p + 4) (p + 4 + sLen)) with
      | some s => some (s, after)
      | none => none

private def dbusReadSigAt? (buf : ByteArray) (limit off : Nat) : Option (String × Nat) :=
  if limit > buf.size || off + 1 > limit then none
  else
    let gLen := (buf.get! off).toNat
    let after := off + 1 + gLen + 1
    if after > limit then none
    else
      match String.fromUTF8? (buf.extract (off + 1) (off + 1 + gLen)) with
      | some s => some (s, after)
      | none => none

structure DbusMessageFrame where
  msgType      : UInt8
  isBigEndian  : Bool
  serial       : UInt32
  replySerial? : Option UInt32 := none
  path?        : Option String := none
  interface?   : Option String := none
  member?      : Option String := none
  errorName?   : Option String := none
  bodySig?     : Option String := none
  rawMsg       : ByteArray
  bodyStart    : Nat
  bodyEnd      : Nat

inductive DbusFrameParse where
  | incomplete
  | invalid (reason : String)
  | ok (frame : DbusMessageFrame) (rest : ByteArray)

def parseDbusMessageFrame (rxBuf : ByteArray) : DbusFrameParse := Id.run do
  if rxBuf.size < 16 then return .incomplete
  let endianByte := rxBuf.get! 0
  if endianByte != 'l'.toUInt8 && endianByte != 'B'.toUInt8 then
    return .invalid "bad_dbus_endian"
  let isBE := endianByte == 'B'.toUInt8
  let msgType := rxBuf.get! 1
  let protoVer := rxBuf.get! 3
  if protoVer != 1 then
    return .invalid "bad_dbus_version"
  let bodyLen := (dbusReadU32 rxBuf isBE 4).toNat
  let serial := dbusReadU32 rxBuf isBE 8
  let fieldsLen := (dbusReadU32 rxBuf isBE 12).toNat
  if fieldsLen > 1048576 || bodyLen > 16777216 then
    return .invalid "dbus_frame_too_large"
  let fEnd := 16 + fieldsLen
  let bodyStart := dbusAlignUp fEnd 8
  let totalLen := bodyStart + bodyLen
  if rxBuf.size < totalLen then
    return .incomplete
  let rawMsg := rxBuf.extract 0 totalLen
  let rest := rxBuf.extract totalLen rxBuf.size
  let mut replySerial? : Option UInt32 := none
  let mut path? : Option String := none
  let mut interface? : Option String := none
  let mut member? : Option String := none
  let mut errorName? : Option String := none
  let mut bodySig? : Option String := none
  let mut fCur : Nat := 16
  while fCur < fEnd do
    fCur := dbusAlignUp fCur 8
    if fCur ≥ fEnd then break
    if fCur + 2 > fEnd then return .invalid "truncated_dbus_header_field"
    let code := rawMsg.get! fCur
    let some (fSig, valOff) := dbusReadSigAt? rawMsg fEnd (fCur + 1)
      | return .invalid "bad_dbus_header_sig"
    if code == 1 && (fSig == "o" || fSig == "s") then
      let some (v, nextOff) := dbusReadStringAt? rawMsg isBE fEnd valOff | return .invalid "bad_dbus_path"
      path? := some v
      fCur := nextOff
    else if code == 2 && fSig == "s" then
      let some (v, nextOff) := dbusReadStringAt? rawMsg isBE fEnd valOff | return .invalid "bad_dbus_iface"
      interface? := some v
      fCur := nextOff
    else if code == 3 && fSig == "s" then
      let some (v, nextOff) := dbusReadStringAt? rawMsg isBE fEnd valOff | return .invalid "bad_dbus_member"
      member? := some v
      fCur := nextOff
    else if code == 4 && fSig == "s" then
      let some (v, nextOff) := dbusReadStringAt? rawMsg isBE fEnd valOff | return .invalid "bad_dbus_error"
      errorName? := some v
      fCur := nextOff
    else if code == 5 && fSig == "u" then
      let up := dbusAlignUp valOff 4
      if up + 4 > fEnd then return .invalid "bad_dbus_reply_serial"
      replySerial? := some (dbusReadU32 rawMsg isBE up)
      fCur := up + 4
    else if code == 8 && fSig == "g" then
      let some (v, nextOff) := dbusReadSigAt? rawMsg fEnd valOff | return .invalid "bad_dbus_body_sig"
      bodySig? := some v
      fCur := nextOff
    else
      let sigChars := fSig.toList.toArray
      let some se := dbusSplitSingleType sigChars 0 | return .invalid "unknown_dbus_header_type"
      let some nextOff := dbusSkipValue 64 rawMsg isBE fEnd valOff sigChars 0 se
        | return .invalid "skip_dbus_header_failed"
      fCur := nextOff
  return .ok {
    msgType, isBigEndian := isBE, serial, replySerial?, path?, interface?, member?, errorName?, bodySig?,
    rawMsg, bodyStart, bodyEnd := totalLen
  } rest

def decodePortalResponseBody? (frame : DbusMessageFrame) : Option (UInt32 × Array String) := Id.run do
  let buf := frame.rawMsg
  let isBE := frame.isBigEndian
  let bStart := frame.bodyStart
  let bEnd := frame.bodyEnd
  if bStart + 8 > bEnd then return none
  let respCode := dbusReadU32 buf isBE bStart
  if respCode != 0 then
    return some (respCode, #[])
  let arrBytes := (dbusReadU32 buf isBE (bStart + 4)).toNat
  let elemStart := dbusAlignUp (bStart + 8) 8
  let arrEnd := elemStart + arrBytes
  if arrEnd > bEnd then return none
  let mut cur := elemStart
  while cur < arrEnd do
    cur := dbusAlignUp cur 8
    if cur ≥ arrEnd then break
    let some (key, afterKey) := dbusReadStringAt? buf isBE arrEnd cur | return none
    let some (vsigStr, valOff) := dbusReadSigAt? buf arrEnd afterKey | return none
    if key == "uris" && vsigStr == "as" then
      let ap := dbusAlignUp valOff 4
      if ap + 4 > arrEnd then return none
      let asBytes := (dbusReadU32 buf isBE ap).toNat
      let mut sCur := ap + 4
      let sEnd := sCur + asBytes
      if sEnd > arrEnd then return none
      let mut uris : Array String := #[]
      while sCur < sEnd do
        let some (u, nextS) := dbusReadStringAt? buf isBE sEnd sCur | return none
        uris := uris.push u
        sCur := nextS
      return some (0, uris)
    else
      let vsig := vsigStr.toList.toArray
      let some vse := dbusSplitSingleType vsig 0 | return none
      let some nextCur := dbusSkipValue 64 buf isBE arrEnd valOff vsig 0 vse | return none
      cur := nextCur
  return some (0, #[])

private def resolveDbusSessionSocketPath? : IO (Option String) := do
  let rawAddr := (← IO.getEnv "DBUS_SESSION_BUS_ADDRESS").getD ""
  for entry in rawAddr.splitOn ";" do
    let t := entry.trimAscii.toString
    if t.startsWith "unix:" then
      for kv in (t.drop 5).toString.splitOn "," do
        if kv.startsWith "path=" then
          let rawP := (kv.drop 5).toString
          if let some bs := percentDecodeNoNul? rawP then
            if let some p := String.fromUTF8? bs then
              if !p.isEmpty then
                return some p
  if let some xdg ← OrbBin.PosixExt.getEnvNonEmpty "XDG_RUNTIME_DIR" then
    let cand := (System.FilePath.mk xdg.trimAscii.toString / "bus").toString
    if (← System.FilePath.pathExists cand) then
      return some cand
  let euid ← OrbBin.PosixExt.geteuid
  let fallback := s!"/run/user/{euid}/bus"
  if (← System.FilePath.pathExists fallback) then
    return some fallback
  return none

private def readDbusFrameTimeout (fd : LeanSys.Posix.Fd) (carry : ByteArray) (budgetMs : Nat) :
    IO (Except String (DbusMessageFrame × ByteArray)) := do
  let tStart ← IO.monoMsNow
  let mut buf := carry
  while true do
    match parseDbusMessageFrame buf with
    | .ok frame rest => return .ok (frame, rest)
    | .invalid reason => return .error reason
    | .incomplete =>
      let elapsed := (← IO.monoMsNow) - tStart
      if elapsed ≥ budgetMs then
        return .error "dbus_timeout"
      let sliceMs : UInt32 := (Nat.min (budgetMs - elapsed) 2500).toUInt32
      match ← LeanSys.Posix.pollReadable fd sliceMs with
      | .error .eagain => pure ()
      | .error _ => return .error "dbus_poll_error"
      | .ok () =>
        let chunk ← LeanSys.Posix.readStreamChunk fd 16384
        if chunk.isEmpty then
          return .error "dbus_eof"
        buf := if buf.isEmpty then chunk else buf ++ chunk
  return .error "dbus_timeout"

private def findAsciiCrlf? (b : ByteArray) : Option Nat := Id.run do
  if b.size < 2 then return none
  for i in [0:b.size - 1] do
    if b.get! i == 0x0D && b.get! (i + 1) == 0x0A then
      return some i
  return none

inductive PortalChooserOutcome where
  | selected (paths : Array String)
  | cancelled
  | unavailable (reason : String)
  deriving Repr

private def runPortalFileChooser (title : String) (directory multiple : Bool)
    (initialDir? : Option String := none) : IO PortalChooserOutcome := do
  let some sockPath ← resolveDbusSessionSocketPath?
    | return .unavailable "no_dbus_session_socket"
  let fd ← match ← LeanSys.Posix.unixConnect sockPath with
    | .ok f => pure f
    | .error _ => return .unavailable "dbus_connect_failed"
  try
    let euid ← OrbBin.PosixExt.geteuid
    let uidHex := LeanSys.Auth.bytesToHexLower (toString euid).toUTF8
    let authWire := (ByteArray.mk #[0]) ++ s!"AUTH EXTERNAL {uidHex}\r\n".toUTF8
    if (← LeanSys.Posix.writeAll fd authWire false).isOk.not then
      return .unavailable "dbus_auth_write_failed"
    let tAuthStart ← IO.monoMsNow
    let mut authBuf := ByteArray.empty
    while (findAsciiCrlf? authBuf).isNone do
      if authBuf.size > 4096 || (← IO.monoMsNow) - tAuthStart ≥ 3000 then
        return .unavailable "dbus_auth_timeout"
      match ← LeanSys.Posix.pollReadable fd 1000 with
      | .error .eagain => pure ()
      | .error _ => return .unavailable "dbus_auth_poll_failed"
      | .ok () =>
        let chunk ← LeanSys.Posix.readStreamChunk fd 512
        if chunk.isEmpty then return .unavailable "dbus_auth_eof"
        authBuf := authBuf ++ chunk
    let some crlfIdx := findAsciiCrlf? authBuf
      | return .unavailable "dbus_auth_bad_line"
    let authLine := String.fromUTF8? (authBuf.extract 0 crlfIdx) |>.getD ""
    if !authLine.startsWith "OK " then
      return .unavailable "dbus_auth_rejected"
    let mut rxCarry := authBuf.extract (crlfIdx + 2) authBuf.size
    if (← LeanSys.Posix.writeAll fd "BEGIN\r\n".toUTF8 false).isOk.not then
      return .unavailable "dbus_begin_write_failed"

    -- 1. Hello (serial 1)
    let helloMsg := buildDbusMessage 1 1 #[
      (1, .objPath "/org/freedesktop/DBus"),
      (2, .str "org.freedesktop.DBus"),
      (3, .str "Hello"),
      (6, .str "org.freedesktop.DBus")
    ]
    if (← LeanSys.Posix.writeAll fd helloMsg false).isOk.not then
      return .unavailable "dbus_hello_write_failed"
    let mut helloDone := false
    let mut guardSteps : Nat := 0
    while !helloDone && guardSteps < 16 do
      guardSteps := guardSteps + 1
      match ← readDbusFrameTimeout fd rxCarry 5000 with
      | .error e => return .unavailable e
      | .ok (frm, rest) =>
        rxCarry := rest
        if frm.replySerial? == some 1 then
          if frm.msgType == 2 then helloDone := true
          else return .unavailable "dbus_hello_error"
    if !helloDone then return .unavailable "dbus_hello_unanswered"

    -- 2. AddMatch for org.freedesktop.portal.Request::Response (serial 2)
    let matchRule := "type='signal',interface='org.freedesktop.portal.Request',member='Response'"
    let addMatchMsg := buildDbusMessage 1 2 #[
      (1, .objPath "/org/freedesktop/DBus"),
      (2, .str "org.freedesktop.DBus"),
      (3, .str "AddMatch"),
      (6, .str "org.freedesktop.DBus"),
      (8, .sig "s")
    ] (dbusPushString ByteArray.empty matchRule)
    if (← LeanSys.Posix.writeAll fd addMatchMsg false).isOk.not then
      return .unavailable "dbus_addmatch_write_failed"
    let mut matchDone := false
    guardSteps := 0
    while !matchDone && guardSteps < 16 do
      guardSteps := guardSteps + 1
      match ← readDbusFrameTimeout fd rxCarry 5000 with
      | .error e => return .unavailable e
      | .ok (frm, rest) =>
        rxCarry := rest
        if frm.replySerial? == some 2 then
          if frm.msgType == 2 then matchDone := true
          else return .unavailable "dbus_addmatch_error"
    if !matchDone then return .unavailable "dbus_addmatch_unanswered"

    -- 3. OpenFile on org.freedesktop.portal.FileChooser (serial 3)
    let handleToken := "orb_" ++ (← randomHexBytes 8)
    let mut opts : Array (String × DbusOptVal) := #[
      ("handle_token", .str handleToken),
      ("modal", .bool true),
      ("directory", .bool directory),
      ("multiple", .bool multiple)
    ]
    if let some dirHint := initialDir? then
      let cleanHint := dirHint.trimAscii.toString
      if !cleanHint.isEmpty && cleanHint.startsWith "/" && !(cleanHint.toList.contains '\x00') then
        let stHint ← OrbBin.PosixExt.statPath cleanHint
        if stHint.exists_ && stHint.isDir then
          opts := opts.push ("current_folder", .cstrBytes cleanHint)
    let openBody := buildPortalOpenFileBody title opts
    let openMsg := buildDbusMessage 1 3 #[
      (1, .objPath "/org/freedesktop/portal/desktop"),
      (2, .str "org.freedesktop.portal.FileChooser"),
      (3, .str "OpenFile"),
      (6, .str "org.freedesktop.portal.Desktop"),
      (8, .sig "ssa{sv}")
    ] openBody
    if (← LeanSys.Posix.writeAll fd openMsg false).isOk.not then
      return .unavailable "portal_openfile_write_failed"

    let mut reqHandlePath : Option String := none
    let mut earlySignals : Array DbusMessageFrame := #[]
    guardSteps := 0
    while reqHandlePath.isNone && guardSteps < 32 do
      guardSteps := guardSteps + 1
      match ← readDbusFrameTimeout fd rxCarry 8000 with
      | .error e => return .unavailable e
      | .ok (frm, rest) =>
        rxCarry := rest
        if frm.replySerial? == some 3 then
          if frm.msgType == 3 then
            return .unavailable (frm.errorName?.getD "portal_openfile_error")
          else if frm.msgType == 2 then
            match dbusReadStringAt? frm.rawMsg frm.isBigEndian frm.bodyEnd frm.bodyStart with
            | some (hPath, _) => reqHandlePath := some hPath
            | none => return .unavailable "portal_bad_handle_reply"
        else if frm.msgType == 4 && frm.interface? == some "org.freedesktop.portal.Request" && frm.member? == some "Response" then
          earlySignals := earlySignals.push frm
    let some expectedPath := reqHandlePath
      | return .unavailable "portal_openfile_unanswered"

    let matchesHandle (frm : DbusMessageFrame) : Bool :=
      frm.path? == some expectedPath || (frm.path?.getD "").endsWith ("/" ++ handleToken)

    for sigFrm in earlySignals do
      if matchesHandle sigFrm then
        match decodePortalResponseBody? sigFrm with
        | some (0, uris) => return .selected (uris.filterMap fileUriToPath?)
        | some (_, _)    => return .cancelled
        | none           => return .unavailable "portal_bad_response_body"

    -- 4. Wait up to 10 minutes for interactive user selection/cancel
    let tWaitStart ← IO.monoMsNow
    while (← IO.monoMsNow) - tWaitStart < 600000 do
      let rem := 600000 - ((← IO.monoMsNow) - tWaitStart)
      match ← readDbusFrameTimeout fd rxCarry rem with
      | .error "dbus_timeout" =>
        return .cancelled
      | .error e =>
        return .unavailable e
      | .ok (frm, rest) =>
        rxCarry := rest
        if frm.msgType == 4 && frm.interface? == some "org.freedesktop.portal.Request" &&
           frm.member? == some "Response" && matchesHandle frm then
          match decodePortalResponseBody? frm with
          | some (0, uris) => return .selected (uris.filterMap fileUriToPath?)
          | some (_, _)    => return .cancelled
          | none           => return .unavailable "portal_bad_response_body"
    return .cancelled
  finally
    discard <| LeanSys.Posix.closeFd fd

private def readCommandStdout? (cmd : String) (args : Array String) : IO (Option String) := do
  try
    let child ← IO.Process.spawn {
      cmd := cmd
      args := args
      stdin := .null
      stdout := .piped
      stderr := .null
    }
    let out ← child.stdout.readToEnd
    let code ← child.wait
    if code == 0 then return some out.trimAscii.toString else return none
  catch _ =>
    return none

private def runCliFilePickerFallback (title : String) (directory multiple : Bool)
    (initialDir? : Option String := none) : IO (Array String) := do
  let validInitialDir? ← do
    match initialDir? with
    | none => pure none
    | some raw =>
      let clean := raw.trimAscii.toString
      if clean.isEmpty then pure none
      else
        let st ← OrbBin.PosixExt.statPath clean
        pure (if st.exists_ && st.isDir then some clean else none)
  if let some zenityBin ← resolveExecutableInPath? "zenity" #["/run/current-system/sw/bin/zenity", "/usr/bin/zenity"] then
    let mut zArgs : Array String := #["--file-selection", s!"--title={title}"]
    if directory then zArgs := zArgs.push "--directory"
    if multiple then zArgs := zArgs ++ #["--multiple", "--separator=\n"]
    if let some d := validInitialDir? then
      zArgs := zArgs.push s!"--filename={OrbBin.PosixExt.stripTrailingSlash d}/"
    match ← readCommandStdout? zenityBin zArgs with
    | some out =>
      return (out.splitOn "\n").toArray.filterMap fun ln =>
        let p := ln.trimAscii.toString
        if p.isEmpty then none else some p
    | none => return #[]
  if let some kdialogBin ← resolveExecutableInPath? "kdialog" #["/run/current-system/sw/bin/kdialog", "/usr/bin/kdialog"] then
    let startDir := validInitialDir?.getD "."
    let kArgs : Array String :=
      if directory then #["--getexistingdirectory", startDir, "--title", title]
      else if multiple then #["--getopenfilename", startDir, "--multiple", "--separate-output", "--title", title]
      else #["--getopenfilename", startDir, "--title", title]
    match ← readCommandStdout? kdialogBin kArgs with
    | some out =>
      return (out.splitOn "\n").toArray.filterMap fun ln =>
        let p := ln.trimAscii.toString
        if p.isEmpty then none else some p
    | none => return #[]
  return #[]

private def pickLinuxPaths (title : String) (directory multiple : Bool)
    (initialDir? : Option String := none) : IO (Array String) := do
  match ← runPortalFileChooser title directory multiple initialDir? with
  | .selected paths => return paths
  | .cancelled => return #[]
  | .unavailable _ => runCliFilePickerFallback title directory multiple initialDir?

private def runDetachedOpen (hostOs : String) (args : Array String) : IO (Except String Unit) := do
  let prog := if hostOs == "macos" then "/usr/bin/open" else "xdg-open"
  runCommandUnit prog args

private def runDetachedOpenDirectory (hostOs : String) (dirPath : String) : IO (Except String Unit) := do
  if hostOs == "macos" then
    return ← runDetachedOpen "macos" #[dirPath]
  if let some gioBin ← resolveExecutableInPath? "gio" #["/run/current-system/sw/bin/gio", "/usr/bin/gio"] then
    if let .ok () ← runCommandUnit gioBin #["open", dirPath] then
      return .ok ()
  runDetachedOpen hostOs #[dirPath]

private def runDetachedRevealFile (hostOs : String) (filePath : String) (fallbackDir : String) : IO (Except String Unit) := do
  if hostOs == "macos" then
    return ← runDetachedOpen "macos" #["-R", filePath]
  let dbusAddr := (← IO.getEnv "DBUS_SESSION_BUS_ADDRESS").getD ""
  if !dbusAddr.trimAscii.toString.isEmpty then
    if let some dbusSend ← resolveExecutableInPath? "dbus-send" #["/run/current-system/sw/bin/dbus-send", "/usr/bin/dbus-send"] then
      let uri := filePathToUri filePath
      let dbusArgs := #[
        "--session", "--print-reply", "--reply-timeout=2500",
        "--dest=org.freedesktop.FileManager1",
        "/org/freedesktop/FileManager1",
        "org.freedesktop.FileManager1.ShowItems",
        s!"array:string:{uri}",
        "string:"
      ]
      if let .ok () ← runCommandUnit dbusSend dbusArgs then
        return .ok ()
  runDetachedOpenDirectory hostOs fallbackDir

private def readSystemToolStdout? (name : String) (fallbacks : Array String) (args : Array String) : IO (Option String) := do
  match ← resolveExecutableInPath? name fallbacks with
  | some bin => readCommandStdout? bin args
  | none => readCommandStdout? name args

private def readProcCpuJiffies : IO (Option (Nat × Nat)) := do
  let raw ← try IO.FS.readFile "/proc/stat" catch _ => pure ""
  let some first := (raw.splitOn "\n").head? | return none
  if !(first.startsWith "cpu ") then return none
  let nums := ((first.drop 4).toString.splitOn " ").filterMap (fun s => s.trimAscii.toString.toNat?)
  if nums.length < 4 then return none
  let total := nums.foldl (· + ·) 0
  let idle := nums[3]! + (if h : 4 < nums.length then nums[4] else 0)
  return if total > 0 then some (total, idle) else none

private def sampleHostConsumers (hostOs : String) : IO (Array JVal) := do
  let mut orbRss : Nat := 0
  let mut orbProcs : Nat := 0
  let mut voiceRss : Nat := 0
  let mut voiceProcs : Nat := 0
  let mut agentRss : Nat := 0
  let mut agentProcs : Nat := 0
  if hostOs != "macos" then
    let procEntries ← try (System.FilePath.mk "/proc").readDir catch _ => pure #[]
    for ent in procEntries do
      if ent.fileName.toNat?.isSome then
        let stTxt ← try IO.FS.readFile (ent.path / "status") catch _ => pure ""
        if !stTxt.isEmpty then
          let mut nm := ""
          let mut rssBytes : Nat := 0
          for ln in stTxt.splitOn "\n" do
            if ln.startsWith "Name:" then
              nm := (ln.drop 5).toString.trimAscii.toString.toLower
            else if rssBytes == 0 && ln.startsWith "VmRSS:" then
              for tok in (ln.drop 6).toString.splitOn " " do
                if rssBytes == 0 then
                  if let some kb := tok.trimAscii.toString.toNat? then
                    rssBytes := kb * 1024
          if rssBytes > 0 && !nm.isEmpty then
            if nm == "orb" || nm == "orb-desktop" || nm == ".orb-desktop-un" || nm == "orb-locald" || nm == "orb-signer" ||
               nm.startsWith "webkitwebproces" || nm.startsWith "webkitnetworkpr" then
              orbRss := orbRss + rssBytes
              orbProcs := orbProcs + 1
            else if nm == "claude" || nm == "codex" || nm == "opencode" || nm == "grok" || nm == "agy" || nm == "vibe" then
              agentRss := agentRss + rssBytes
              agentProcs := agentProcs + 1
            else if nm.startsWith "python" || nm == "orb-voice" then
              let cmdRaw ← try IO.FS.readBinFile (ent.path / "cmdline") catch _ => pure ByteArray.empty
              let cmdStr := (String.ofList (cmdRaw.data.toList.map fun b => if b < 32 || b >= 127 then ' ' else Char.ofNat b.toNat)).toLower
              if ((cmdStr.splitOn "voice/worker.py").length > 1) || ((cmdStr.splitOn "orb-voice").length > 1) then
                voiceRss := voiceRss + rssBytes
                voiceProcs := voiceProcs + 1
  else if let some psOut ← readSystemToolStdout? "ps" #["/bin/ps", "/usr/bin/ps"] #["-axo", "rss=,comm="] then
    for ln in psOut.splitOn "\n" do
      let t := ln.trimAscii.toString
      if !t.isEmpty then
        let cols := (t.splitOn " ").filter (fun s => !s.isEmpty)
        if let rssStr :: commParts := cols then
          let rssBytes := (rssStr.toNat?.getD 0) * 1024
          let commFull := (String.intercalate " " commParts).trimAscii.toString
          let base := ((commFull.splitOn "/").getLast?.getD commFull).toLower
          if base == "orb" || base == "orb-locald" || base == "orb-signer" then
            orbRss := orbRss + rssBytes
            orbProcs := orbProcs + 1
          else if ((commFull.toLower.splitOn "voice/worker.py").length > 1) || ((commFull.toLower.splitOn "orb-voice").length > 1) then
            voiceRss := voiceRss + rssBytes
            voiceProcs := voiceProcs + 1
          else if base == "claude" || base == "codex" || base == "opencode" || base == "grok" || base == "agy" || base == "vibe" then
            agentRss := agentRss + rssBytes
            agentProcs := agentProcs + 1
  return #[
    .obj #[("label", .str "Orb"), ("memory", JVal.nat orbRss), ("processes", JVal.nat orbProcs)],
    .obj #[("label", .str "Voice"), ("memory", JVal.nat voiceRss), ("processes", JVal.nat voiceProcs)],
    .obj #[("label", .str "Local agents"), ("memory", JVal.nat agentRss), ("processes", JVal.nat agentProcs)]
  ]

private def sampleHostMetricsCached (stRef : IO.Ref LocaldState) (details : Bool) : IO JVal := do
  let nowMono ← IO.monoMsNow
  let st ← stRef.get
  if st.lastMetricsMonoMs > 0 && nowMono - st.lastMetricsMonoMs < 2500 &&
     st.lastMetricsSnap != .null && (!details || st.lastMetricsDetails) then
    return st.lastMetricsSnap
  let nowSec ← OrbBin.PosixExt.nowEpoch
  let sampledAtMs := nowSec.toNat * 1000
  let hostOs := st.hostOs
  let mut memTotal := st.cachedMemTotal
  let mut ncpu := st.cachedLogicalCpu
  let mut nextCpuTotal := st.prevCpuTotal
  let mut nextCpuIdle := st.prevCpuIdle
  let mut memUsed : Nat := 0
  let mut diskTotal : Nat := 0
  let mut diskUsed : Nat := 0
  let mut cpuPct? : Option Nat := none
  if hostOs == "macos" then
    if memTotal == 0 then
      if let some hwOut ← readSystemToolStdout? "sysctl" #["/usr/sbin/sysctl", "/sbin/sysctl"] #["-n", "hw.memsize"] then
        memTotal := hwOut.toNat?.getD 0
    if ncpu == 0 then
      if let some cpuOut ← readSystemToolStdout? "sysctl" #["/usr/sbin/sysctl", "/sbin/sysctl"] #["-n", "hw.logicalcpu"] then
        ncpu := max 1 (cpuOut.toNat?.getD 1)
    if ncpu == 0 then ncpu := 1
    if let some vmOut ← readSystemToolStdout? "vm_stat" #["/usr/bin/vm_stat"] #[] then
      let lines := vmOut.splitOn "\n"
      let mut pageSize : Nat := 16384
      if let some first := lines.head? then
        for tok in first.splitOn " " do
          if let some ps := tok.toNat? then
            if ps ≥ 4096 then pageSize := ps
      let parseVmPages (pfx : String) : Nat := Id.run do
        for ln in lines do
          if ln.startsWith pfx then
            let rhs := ((ln.splitOn ":").drop 1 |> String.intercalate ":").trimAscii.toString
            let clean := if rhs.endsWith "." then (rhs.dropEnd 1).toString else rhs
            if let some n := clean.trimAscii.toString.toNat? then return n
        return 0
      let active := parseVmPages "Pages active"
      let wired := parseVmPages "Pages wired down"
      let comp := parseVmPages "Pages occupied by compressor"
      let usedCandidate := (active + wired + comp) * pageSize
      if memTotal > 0 then
        memUsed := min usedCandidate memTotal
    if let some psOut ← readSystemToolStdout? "ps" #["/bin/ps", "/usr/bin/ps"] #["-A", "-o", "%cpu="] then
      let mut tenthsSum : Nat := 0
      for ln in psOut.splitOn "\n" do
        let t := ln.trimAscii.toString
        if !t.isEmpty then
          match t.splitOn "." with
          | [w] => tenthsSum := tenthsSum + (w.toNat?.getD 0) * 10
          | [w, f] =>
            let d1 := ((f.take 1).toString.toNat?).getD 0
            tenthsSum := tenthsSum + (w.toNat?.getD 0) * 10 + d1
          | _ => pure ()
      let normPct := min 100 ((tenthsSum / ncpu + 5) / 10)
      cpuPct? := some normPct
  else
    let memInfo ← try IO.FS.readFile "/proc/meminfo" catch _ => pure ""
    if !memInfo.isEmpty then
      let parseKb (k : String) : Nat := Id.run do
        for ln in memInfo.splitOn "\n" do
          if ln.startsWith k then
            for tok in (ln.drop k.length).toString.splitOn " " do
              if let some n := tok.trimAscii.toString.toNat? then return n * 1024
        return 0
      if memTotal == 0 then memTotal := parseKb "MemTotal:"
      let avail := parseKb "MemAvailable:"
      if memTotal > avail && avail > 0 then memUsed := memTotal - avail
    if let some (curTot, curIdle) ← readProcCpuJiffies then
      if st.prevCpuTotal > 0 && curTot > st.prevCpuTotal then
        let dTot := curTot - st.prevCpuTotal
        let dIdle := if curIdle ≥ st.prevCpuIdle then curIdle - st.prevCpuIdle else 0
        let dBusy := if dTot ≥ dIdle then dTot - dIdle else 0
        cpuPct? := some (min 100 ((dBusy * 100 + dTot / 2) / dTot))
        nextCpuTotal := curTot
        nextCpuIdle := curIdle
      else
        IO.sleep 25
        if let some (curTot2, curIdle2) ← readProcCpuJiffies then
          if curTot2 > curTot then
            let dTot := curTot2 - curTot
            let dIdle := if curIdle2 ≥ curIdle then curIdle2 - curIdle else 0
            let dBusy := if dTot ≥ dIdle then dTot - dIdle else 0
            cpuPct? := some (min 100 ((dBusy * 100 + dTot / 2) / dTot))
            nextCpuTotal := curTot2
            nextCpuIdle := curIdle2
          else
            cpuPct? := some 0
            nextCpuTotal := curTot2
            nextCpuIdle := curIdle2
        else
          nextCpuTotal := curTot
          nextCpuIdle := curIdle
  let (vfsTot, vfsUsed) ← OrbBin.PosixExt.statvfsBytes "/"
  if vfsTot > 0 then
    diskTotal := vfsTot.toNat
    diskUsed := vfsUsed.toNat
  else if let some dfOut ← readSystemToolStdout? "df" #["/bin/df", "/usr/bin/df", "/run/current-system/sw/bin/df"] #["-k", "/"] then
    if let some dataLn := (dfOut.splitOn "\n").drop 1 |>.head? then
      let cols := (dataLn.splitOn " ").filter (fun s => !s.trimAscii.toString.isEmpty)
      if cols.length ≥ 4 then
        diskTotal := (cols[1]!.toNat?.getD 0) * 1024
        diskUsed := (cols[2]!.toNat?.getD 0) * 1024
  let consumers ← if details then sampleHostConsumers hostOs else pure #[]
  let cpuVal : JVal := match cpuPct? with | some n => JVal.nat n | none => .null
  let memPctVal : JVal :=
    if memTotal > 0 then
      let tenths := (memUsed * 1000 + memTotal / 2) / memTotal
      .num s!"{tenths / 10}.{tenths % 10}"
    else .null
  let histPoint : JVal := .obj #[
    ("time", JVal.nat sampledAtMs),
    ("cpu", cpuVal),
    ("gpu", .null),
    ("memory", memPctVal)
  ]
  let snap ← stRef.modifyGet fun s =>
    let cutoff := if sampledAtMs > 60000 then sampledAtMs - 60000 else 0
    let keptHist := (s.metricsHistory.filter (fun (ts, _) => ts ≥ cutoff)).push (sampledAtMs, histPoint)
    let out : JVal := .obj #[
      ("sampled_at", JVal.nat sampledAtMs),
      ("cpu_percent", cpuVal),
      ("gpu_percent", .null),
      ("memory_used", JVal.nat memUsed),
      ("memory_total", JVal.nat memTotal),
      ("memory_used_bytes", JVal.nat memUsed),
      ("memory_total_bytes", JVal.nat memTotal),
      ("disk_used", JVal.nat diskUsed),
      ("disk_total", JVal.nat diskTotal),
      ("history", .arr (keptHist.map (·.2))),
      ("consumers", .arr consumers)
    ]
    (out, { s with
        cachedMemTotal := if memTotal > 0 then memTotal else s.cachedMemTotal
        cachedLogicalCpu := if ncpu > 0 then ncpu else s.cachedLogicalCpu
        prevCpuTotal := if nextCpuTotal > 0 then nextCpuTotal else s.prevCpuTotal
        prevCpuIdle := if nextCpuTotal > 0 then nextCpuIdle else s.prevCpuIdle
        lastMetricsMonoMs := nowMono
        lastMetricsDetails := details
        lastMetricsSnap := out
        metricsHistory := keptHist })
  return snap

private def appendDiagnosticsLines (st : LocaldState) (lines : Array String) : IO Unit := do
  let some logsDir := logsDirPath? st | return ()
  if lines.isEmpty then return ()
  try
    IO.FS.createDirAll logsDir
    let _ ← OrbBin.PosixExt.chmod logsDir.toString 0o700
    let epoch ← OrbBin.PosixExt.nowEpoch
    let logFile := logsDir / s!"orb-{formatUtcYmd epoch}.jsonl"
    let existingSize ← try
      let m ← logFile.metadata
      pure m.byteSize.toNat
    catch _ => pure 0
    if existingSize ≥ 20 * 1024 * 1024 then return ()
    let h ← IO.FS.Handle.mk logFile .append
    for line in lines do
      if line.utf8ByteSize ≤ 16384 && !(line.contains '\n') && !(line.contains '\r') then
        h.putStr (line ++ "\n")
    h.flush
  catch _ =>
    pure ()

private def ensureMachineId (stRef : IO.Ref LocaldState) : IO String := do
  let st ← stRef.get
  if !st.machineId.isEmpty then return st.machineId
  match resolveOrbStateDir st with
  | none =>
    let fallback ← randomUuidV4
    stRef.modify fun s => { s with machineId := fallback }
    return fallback
  | some dir =>
    let idFile := dir / "machine-id"
    let loaded? ← try
      if (← idFile.pathExists) then
        let txt := (← IO.FS.readFile idFile).trimAscii.toString
        pure (if txt.isEmpty then none else some txt)
      else pure none
    catch _ => pure none
    match loaded? with
    | some mid =>
      stRef.modify fun s => { s with machineId := mid }
      return mid
    | none =>
      let fresh ← randomUuidV4
      let _ ← OrbBin.PosixExt.writeAtomicPrivate0600 idFile (fresh ++ "\n").toUTF8
      stRef.modify fun s => { s with machineId := fresh }
      return fresh

private def canonicalizeExistingPath? (raw : String) : IO (Option String) := do
  let p := raw.trimAscii.toString
  if p.isEmpty || (p.splitOn "/").contains ".." then return none
  try
    let rp ← IO.FS.realPath (System.FilePath.mk p)
    let s := OrbBin.PosixExt.stripTrailingSlash rp.toString
    return some (if s.isEmpty then "/" else s)
  catch _ =>
    return none

private def isCanonicalWithinRoot (candReal rootReal : String) : Bool :=
  rootReal != "/" && !rootReal.isEmpty &&
  (candReal == rootReal || candReal.startsWith (if rootReal.endsWith "/" then rootReal else rootReal ++ "/"))

private def skippedUploadFolderNames : Array String :=
  #[".git", "node_modules", ".lake", "target", ".DS_Store", "__pycache__", ".venv", ".next", "dist"]

private partial def walkFolderForUploadAux (rootCanon : String) (depth : Nat)
    (dirFp : System.FilePath) (relPrefix : String)
    (acc : Array (String × String × String × Nat)) : IO (Array (String × String × String × Nat)) := do
  if depth > 64 || acc.size ≥ 4096 then
    return acc
  let rawEntries ← try dirFp.readDir catch _ => pure #[]
  let entries := rawEntries.qsort (fun a b => a.fileName < b.fileName)
  let mut out := acc
  for entry in entries do
    if out.size ≥ 4096 then break
    let name := entry.fileName
    if skippedUploadFolderNames.contains name then
      continue
    let st ← OrbBin.PosixExt.statPath entry.path.toString
    if !st.exists_ || st.isSymlink then
      continue
    if st.isDir then
      out ← walkFolderForUploadAux rootCanon (depth + 1) entry.path s!"{relPrefix}/{name}" out
    else if st.isReg then
      if let some fpReal ← canonicalizeExistingPath? entry.path.toString then
        if isCanonicalWithinRoot fpReal rootCanon then
          let idSt ← OrbBin.PosixExt.statIdentity fpReal false
          out := out.push (name, fpReal, s!"{relPrefix}/{name}", idSt.size.toNat)
  return out

private def walkFolderForUpload (rootCanon : String) (displayName? : Option String := none) :
    IO (Array (String × String × String × Nat)) := do
  let baseName :=
    match displayName? with
    | some n => if n.isEmpty then ((System.FilePath.mk rootCanon).fileName.getD "Folder") else n
    | none => (System.FilePath.mk rootCanon).fileName.getD "Folder"
  walkFolderForUploadAux rootCanon 0 (System.FilePath.mk rootCanon) baseName #[]

private def checkCanonicalUploadRead (st : LocaldState) (rawPath : String) : IO (Option System.FilePath) := do
  let p := rawPath.trimAscii.toString
  if p.isEmpty || !p.startsWith "/" || (p.splitOn "/").contains ".." then
    return none
  let lstat ← OrbBin.PosixExt.statPath p
  if !lstat.exists_ || !lstat.isReg || lstat.isSymlink then
    return none
  let some candReal ← canonicalizeExistingPath? p | return none
  if st.grantedUploadFiles.contains candReal then
    return some (System.FilePath.mk candReal)
  if st.grantedUploadBatches.any (fun (_, files) => files.contains candReal) then
    return some (System.FilePath.mk candReal)
  for g in st.grantedFolders do
    if let some rootReal ← canonicalizeExistingPath? g then
      if isCanonicalWithinRoot candReal rootReal then
        return some (System.FilePath.mk candReal)
  return none

private def collectAllowedBrowseRoots (st : LocaldState) : IO (Array String) := do
  let mut rawRoots : Array String := st.grantedBrowseRoots ++ st.grantedFolders
  for (_, bval) in st.bindingsEntries do
    if let some cwd := bval.fieldStr? "cwd" then
      rawRoots := rawRoots.push cwd
  for orig in st.localOrigins do
    if !orig.workingDirectory.isEmpty && orig.workingDirectory != "." then
      rawRoots := rawRoots.push orig.workingDirectory
  if let some sdir := resolveOrbStateDir st then
    rawRoots := rawRoots.push (sdir / "local-workspaces").toString
    rawRoots := rawRoots.push (sdir / "project-context").toString
    rawRoots := rawRoots.push (sdir / "staged-uploads").toString
  if !st.homeDir.trimAscii.toString.isEmpty then
    let h := System.FilePath.mk st.homeDir.trimAscii.toString
    rawRoots := rawRoots.push (h / ".orb" / "local-workspaces").toString
    rawRoots := rawRoots.push (h / ".gemini" / "antigravity-cli" / "brain").toString
    rawRoots := rawRoots.push (h / ".gemini" / "antigravity" / "brain").toString
  let mut canon : Array String := #[]
  for r in rawRoots do
    if let some rp ← canonicalizeExistingPath? r then
      if rp != "/" && !canon.contains rp then
        canon := canon.push rp
  return canon

private def checkCanonicalBrowseRoot (st : LocaldState) (rawRoot : String) : IO (Option String) := do
  let some rootReal ← canonicalizeExistingPath? rawRoot | return none
  if rootReal == "/" then return none
  let lstat ← OrbBin.PosixExt.statPath rootReal
  if !lstat.exists_ || !lstat.isDir then return none
  let allowed ← collectAllowedBrowseRoots st
  if allowed.any (fun ar => isCanonicalWithinRoot rootReal ar) then
    return some rootReal
  return none

def isSecretRelPath (rel : String) : Bool := Id.run do
  let norm := (rel.replace "\\" "/").toLower
  let parts := (norm.splitOn "/").filter (fun s => !s.isEmpty)
  let name := parts.getLast?.getD norm
  if parts.any (fun p => p == ".git" || p == ".ssh" || p == ".aws" || p == ".codex" || p == ".claude" || p == ".env" || p.startsWith ".env.") then
    return true
  return name == ".env" || name.startsWith ".env." || name.endsWith ".pem" || name.endsWith ".key" ||
    name == "id_rsa" || name.startsWith "id_rsa." || name.startsWith "id_ed25519" ||
    ((name.splitOn "credentials").length > 1) || name == "auth.json" || name == "secrets" ||
    name == "secrets.yaml" || name == "secrets.yml" || name == "secrets.json" ||
    name.endsWith ".p12" || name.endsWith ".pfx"

private def isSafeRelSubpath (rel : String) : Option String := Id.run do
  let norm := rel.replace "\\" "/"
  if norm.startsWith "/" then return none
  let parts := norm.splitOn "/"
  if parts.any (fun p => p == ".." || p.toList.any (fun c => c.toNat < 0x20 || c.toNat == 0x7F)) then
    return none
  let clean := parts.filter (fun p => !p.isEmpty && p != ".")
  if clean.isEmpty then return none
  return some (String.intercalate "/" clean)

private def sanitizeSlug (raw : String) : String :=
  let chars := raw.trimAscii.toString.toList.map fun c =>
    if ('a' ≤ c && c ≤ 'z') || ('A' ≤ c && c ≤ 'Z') || ('0' ≤ c && c ≤ '9') || c == '-' || c == '_' || c == '.' then c
    else '-'
  let s := (String.ofList chars).trimAscii.toString
  if s.isEmpty || s == "." || s == ".." then "default" else (s.take 80).toString

/-! ### Persistent Local Voice Worker (`orb/voice/worker.py`) -/

private def supportedVoiceLanguages : Array String := #[
  "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko"
]

private def pinnedVoiceModelRepo : String :=
  "MarkChen1214/cohere-transcribe-03-2026-MLX-Mixed-2bit3bit4bit"

private def pinnedVoiceModelRevision : String :=
  "553445e84959f9ec3fcd43443bce75ea05c400f3"

private def pinnedLinuxVoiceModelRepo : String :=
  "cstr/cohere-transcribe-03-2026-GGUF"

private def pinnedLinuxVoiceModelRevision : String :=
  "4e98a8c31c95a92d651e60e3bfae4fe29fc6e026"

private def stopVoiceWorkerProc (srv? : Option VoiceWorkerProc) : IO Unit := do
  if let some srv := srv? then
    try srv.child.kill catch _ => pure ()
    try discard <| srv.child.wait catch _ => pure ()

private def resolveVoiceHome (st : LocaldState) : System.FilePath :=
  if st.hostOs == "macos" && !st.homeDir.trimAscii.toString.isEmpty then
    System.FilePath.mk st.homeDir.trimAscii.toString / "Library" / "Application Support" / "Orb" / "voice"
  else if !st.orbStateDir.trimAscii.toString.isEmpty then
    System.FilePath.mk st.orbStateDir.trimAscii.toString / "voice"
  else
    System.FilePath.mk "/tmp/orb-voice"

private def resolveVoiceScriptPath? (st : LocaldState) : IO (Option String) := do
  if let some envScript ← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_WORKER" then
    if (← System.FilePath.pathExists envScript) then return some envScript
  let appPath ← IO.appPath
  let mut cands : Array System.FilePath := #[
    System.FilePath.mk "orb/voice/worker.py",
    resolveVoiceHome st / "runtime" / "worker.py"
  ]
  if let some binDir := appPath.parent then
    cands := cands.push (binDir / ".." / "Resources" / "voice" / "worker.py")
    cands := cands.push (binDir / ".." / "share" / "orb-desktop" / "voice" / "worker.py")
    cands := cands.push (binDir / ".." / "voice" / "worker.py")
    cands := cands.push (binDir / ".." / ".." / ".." / ".." / "orb" / "voice" / "worker.py")
    cands := cands.push (binDir / ".." / ".." / ".." / "orb" / "voice" / "worker.py")
  for c in cands do
    if (← c.pathExists) then
      if let some rp ← canonicalizeExistingPath? c.toString then
        return some rp
      return some c.toString
  return none

private def resolveVoicePython? (st : LocaldState) (fakeMode : Bool) : IO (Option String) := do
  if let some envPy ← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_PYTHON" then
    if (← System.FilePath.pathExists envPy) then return some envPy
  let vhome := resolveVoiceHome st
  let mut cands : Array String := #[
    (vhome / ".venv" / "bin" / "python3").toString,
    (vhome / ".venv" / "bin" / "python").toString
  ]
  if !st.homeDir.trimAscii.toString.isEmpty then
    let h := System.FilePath.mk st.homeDir.trimAscii.toString
    cands := cands.push (h / ".orb" / "voice" / ".venv" / "bin" / "python3").toString
    cands := cands.push (h / ".orb" / "voice" / "venv" / "bin" / "python3").toString
  for c in cands do
    if (← System.FilePath.pathExists c) then
      return some c
  let hasLinuxCohere ← (OrbBin.PosixExt.getEnvNonEmpty "VOICED_COHERE_LIB").map Option.isSome
  if fakeMode || hasLinuxCohere then
    return (← resolveExecutableInPath? "python3" #[
      "/opt/homebrew/bin/python3",
      "/usr/bin/python3",
      "/usr/local/bin/python3",
      "/run/current-system/sw/bin/python3"
    ])
  return none

private def resolveVoiceModelDir (st : LocaldState) : IO String := do
  if let some envDir ← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_MODEL_DIR" then
    return envDir
  let repoSlug := if st.hostOs == "linux" then "models--cstr--cohere-transcribe-03-2026-GGUF" else "models--MarkChen1214--cohere-transcribe-03-2026-MLX-Mixed-2bit3bit4bit"
  let rev := if st.hostOs == "linux" then pinnedLinuxVoiceModelRevision else pinnedVoiceModelRevision
  if let some hfCache ← OrbBin.PosixExt.getEnvNonEmpty "HF_HUB_CACHE" then
    return (System.FilePath.mk hfCache / repoSlug / "snapshots" / rev).toString
  let home := if st.homeDir.trimAscii.toString.isEmpty then "/tmp" else st.homeDir.trimAscii.toString
  return (System.FilePath.mk home / ".cache" / "huggingface" / "hub" / repoSlug / "snapshots" / rev).toString

private def isVoiceModelPresent (modelDir : String) : IO Bool := do
  let d := System.FilePath.mk modelDir
  if (← (d / "config.json").pathExists) && (← (d / "model.safetensors").pathExists) then
    return true
  for fn in #["cohere-transcribe-q4_k.gguf", "cohere-transcribe-q5_0.gguf", "cohere-transcribe-q8_0.gguf", "cohere-transcribe-f16.gguf"] do
    if (← (d / fn).pathExists) then
      return true
  return false

private def detectHostArch : IO String := do
  match ← readSystemToolStdout? "uname" #["/usr/bin/uname", "/bin/uname", "/run/current-system/sw/bin/uname"] #["-m"] with
  | some a =>
    let clean := a.trimAscii.toString.toLower
    if clean == "arm64" || clean == "aarch64" then return "aarch64"
    return clean
  | none => return "unknown"

private def sendVoiceWorkerOp (st : LocaldState) (op : String) (extraFields : Array (String × JVal) := #[])
    (rawAudio : ByteArray := ByteArray.empty) : IO (Except String JVal) := do
  let fakeMode := ((← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_FAKE").getD "") == "1"
  let some scriptPath ← resolveVoiceScriptPath? st
    | return .error "python_missing: voice worker script not found"
  let some pyBin ← resolveVoicePython? st fakeMode
    | return .error "python_missing: Voice runtime not installed"
  let modelDir ← resolveVoiceModelDir st
  if !fakeMode && !(← isVoiceModelPresent modelDir) && (op == "load" || op == "transcribe") then
    return .error "model_missing: Speech model not downloaded"
  voiceWorkerMutex.atomically do
    let mut cur ← get
    if let some existing := cur then
      if existing.pythonBin != pyBin || existing.scriptPath != scriptPath then
        stopVoiceWorkerProc (some existing)
        cur := none
      else if (← try existing.child.tryWait catch _ => pure (some 1)).isSome then
        stopVoiceWorkerProc (some existing)
        cur := none
    let srv ← match cur with
      | some s => pure s
      | none =>
        try
          let envPairs ← OrbBin.PosixExt.currentEnvPairs
          let mut childEnv : Array (String × Option String) := envPairs.map fun (k, v) => (k, some v)
          childEnv := childEnv.push ("ORB_VOICE_MODEL_DIR", some modelDir)
          if fakeMode then
            childEnv := childEnv.push ("ORB_VOICE_FAKE", some "1")
          let rawChild ← IO.Process.spawn {
            cmd := pyBin
            args := #[scriptPath]
            env := childEnv
            stdin := .piped
            stdout := .piped
            stderr := .null
          }
          let (stdinH, child) ← rawChild.takeStdin
          let fresh : VoiceWorkerProc := { pythonBin := pyBin, scriptPath := scriptPath, nextReqId := 1, stdinH := stdinH, child := child }
          set (some fresh)
          pure fresh
        catch e =>
          set (none : Option VoiceWorkerProc)
          return .error s!"python_missing: {e}"
    let reqId := srv.nextReqId
    set (some { srv with nextReqId := reqId + 1 })
    let mut fields : Array (String × JVal) := #[("id", JVal.nat reqId), ("op", .str op)] ++ extraFields
    if !rawAudio.isEmpty then
      fields := fields.push ("audio_bytes", JVal.nat rawAudio.size)
    let hdrLine := renderCompact (.obj fields) ++ "\n"
    try
      srv.stdinH.putStr hdrLine
      if !rawAudio.isEmpty then
        srv.stdinH.write rawAudio
      srv.stdinH.flush
      let line ← srv.child.stdout.getLine
      let trimmed := line.trimAscii.toString
      if trimmed.isEmpty then
        let curNow ← get
        stopVoiceWorkerProc curNow
        set (none : Option VoiceWorkerProc)
        return .error "worker_exited"
      match OrbBin.Json.parse trimmed with
      | .error e =>
        let curNow ← get
        stopVoiceWorkerProc curNow
        set (none : Option VoiceWorkerProc)
        return .error s!"protocol: {e}"
      | .ok resp =>
        if (resp.fieldBool? "ok") == some true then
          return .ok ((resp.field? "result").getD (.obj #[]))
        else
          let errObj := (resp.field? "error").getD (.obj #[])
          let code := (errObj.fieldStr? "code").getD "error"
          let msg := (errObj.fieldStr? "message").getD "Voice worker error"
          return .error s!"{code}: {msg}"
    catch e =>
      let curNow ← get
      stopVoiceWorkerProc curNow
      set (none : Option VoiceWorkerProc)
      return .error s!"worker_exited: {e}"

private def cancelVoiceWorker : IO Bool := do
  voiceWorkerMutex.atomically do
    let cur ← get
    set (none : Option VoiceWorkerProc)
    match cur with
    | none => return false
    | some srv =>
      stopVoiceWorkerProc (some srv)
      return true

/-! ### Native Host Microphone Recorder (`pw-record` / `parec` / `arecord`) -/

private def voiceRecorderSampleRate : Nat := 16000

private def formatMilliJson (milli : Nat) : JVal :=
  let whole := milli / 1000
  let frac := milli % 1000
  let pad :=
    if frac < 10 then s!"00{frac}"
    else if frac < 100 then s!"0{frac}"
    else toString frac
  .num s!"{whole}.{pad}"

private def encodePcm16MonoWav (pcm : ByteArray) : ByteArray := Id.run do
  let alignedLen := pcm.size - (pcm.size % 2)
  let body := if alignedLen == pcm.size then pcm else pcm.extract 0 alignedLen
  let dataBytes := body.size
  let riffChunkSize := 36 + dataBytes
  let pushU16LE (b : ByteArray) (v : Nat) : ByteArray :=
    (b.push (v &&& 0xFF).toUInt8).push ((v >>> 8) &&& 0xFF).toUInt8
  let pushU32LE (b : ByteArray) (v : Nat) : ByteArray :=
    (((b.push (v &&& 0xFF).toUInt8).push ((v >>> 8) &&& 0xFF).toUInt8).push ((v >>> 16) &&& 0xFF).toUInt8).push ((v >>> 24) &&& 0xFF).toUInt8
  let mut out := ByteArray.emptyWithCapacity (44 + dataBytes)
  out := out ++ "RIFF".toUTF8
  out := pushU32LE out riffChunkSize
  out := out ++ "WAVEfmt ".toUTF8
  out := pushU32LE out 16
  out := pushU16LE out 1       -- PCM
  out := pushU16LE out 1       -- mono
  out := pushU32LE out 16000   -- 16 kHz
  out := pushU32LE out 32000   -- byte rate
  out := pushU16LE out 2       -- block align
  out := pushU16LE out 16      -- 16-bit
  out := out ++ "data".toUTF8
  out := pushU32LE out dataBytes
  return out ++ body

private def levelMilliFromPcmChunk (chunk : ByteArray) : Nat := Id.run do
  let sampleCount := chunk.size / 2
  if sampleCount == 0 then return 0
  let mut sumSq : Float := 0.0
  for i in [0:sampleCount] do
    let lo := chunk.get! (i * 2) |>.toNat
    let hi := chunk.get! (i * 2 + 1) |>.toNat
    let u16 := lo ||| (hi <<< 8)
    let signed : Int := if u16 ≥ 32768 then (u16 : Int) - 65536 else (u16 : Int)
    let norm : Float := Float.ofInt signed / 32768.0
    sumSq := sumSq + norm * norm
  let rms := Float.sqrt (sumSq / Float.ofNat sampleCount)
  let clampedRms := if rms > 1.0e-6 then rms else 1.0e-6
  let db := 20.0 * (Float.log clampedRms / 2.302585092994046)
  let raw := (db + 55.0) / 45.0
  let clamped := if raw < 0.0 then 0.0 else if raw > 1.0 then 1.0 else raw
  return (clamped * 1000.0).toUInt64.toNat

private def stopVoiceRecorderProc (rec? : Option VoiceRecorderProc) : IO Unit := do
  if let some r := rec? then
    r.runningRef.set false
    if let some child := r.child? then
      try child.kill catch _ => pure ()
      try discard <| child.wait catch _ => pure ()
    if let some t := r.readerTask? then
      try discard <| IO.wait t catch _ => pure ()

private def resolveVoiceRecorderCandidates (maxSamples : Nat) : IO (Array (String × String × Array String)) := do
  let mut out : Array (String × String × Array String) := #[]
  if let some pw ← resolveExecutableInPath? "pw-record" #[
      "/run/current-system/sw/bin/pw-record",
      "/usr/bin/pw-record",
      "/usr/local/bin/pw-record"
    ] then
    out := out.push ("pw-record", pw, #[
      "--raw", "--rate=16000", "--channels=1", "--format=s16",
      s!"--sample-count={maxSamples}", "-"
    ])
  if let some pa ← resolveExecutableInPath? "parec" #[
      "/run/current-system/sw/bin/parec",
      "/usr/bin/parec",
      "/usr/local/bin/parec"
    ] then
    out := out.push ("parec", pa, #[
      "--raw", "--rate=16000", "--channels=1", "--format=s16le"
    ])
  if let some ar ← resolveExecutableInPath? "arecord" #[
      "/run/current-system/sw/bin/arecord",
      "/usr/bin/arecord",
      "/usr/local/bin/arecord"
    ] then
    out := out.push ("arecord", ar, #[
      "-q", "-t", "raw", "-f", "S16_LE", "-r", "16000", "-c", "1", "-"
    ])
  return out

private def hasNativeVoiceRecorder : IO Bool := do
  let fakeMode := ((← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_FAKE").getD "") == "1"
  if fakeMode then return true
  let cands ← resolveVoiceRecorderCandidates 16000
  return !cands.isEmpty

private def startVoiceRecorder (maxSeconds : Nat) : IO (Except String JVal) := do
  let clampedSecs := if maxSeconds == 0 then 120 else Nat.min maxSeconds 600
  let maxSamples := clampedSecs * voiceRecorderSampleRate
  let maxBytes := maxSamples * 2
  let nowMs := (← OrbBin.PosixExt.nowEpoch).toNat * 1000
  let fakeMode := ((← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_FAKE").getD "") == "1"
  -- Always stop any previous recorder before starting a new one.
  let prev? ← voiceRecorderMutex.atomically do
    let cur ← get
    set (none : Option VoiceRecorderProc)
    return cur
  stopVoiceRecorderProc prev?
  if fakeMode then
    -- Synthetic 0.25s @ 16kHz non-silent s16le tone (amplitude 4000) for deterministic tests.
    let mut synth := ByteArray.emptyWithCapacity 8000
    let lo : UInt8 := (4000 &&& 0xFF).toUInt8
    let hi : UInt8 := ((4000 >>> 8) &&& 0xFF).toUInt8
    for _ in [0:4000] do
      synth := (synth.push lo).push hi
    let pcmRef ← IO.mkRef synth
    let levelMilliRef ← IO.mkRef (levelMilliFromPcmChunk synth)
    let runningRef ← IO.mkRef true
    let maxReachedRef ← IO.mkRef false
    let proc : VoiceRecorderProc := {
      recorder := "fake"
      startedAtMs := nowMs
      maxBytes := maxBytes
      child? := none
      readerTask? := none
      pcmRef := pcmRef
      levelMilliRef := levelMilliRef
      runningRef := runningRef
      maxReachedRef := maxReachedRef
    }
    voiceRecorderMutex.atomically do set (some proc)
    return .ok (.obj #[("started_at", JVal.nat nowMs), ("recorder", .str "fake")])
  let cands ← resolveVoiceRecorderCandidates maxSamples
  if cands.isEmpty then
    return .error "no_device: No microphone recorder (pw-record/parec/arecord) was found on this host."
  let mut lastErr := "No microphone was found."
  for (recName, binPath, binArgs) in cands do
    try
      let child ← IO.Process.spawn {
        cmd := binPath
        args := binArgs
        stdin := .null
        stdout := .piped
        stderr := .null
      }
      let pcmRef ← IO.mkRef ByteArray.empty
      let levelMilliRef ← IO.mkRef 0
      let runningRef ← IO.mkRef true
      let maxReachedRef ← IO.mkRef false
      let readerTask ← IO.asTask (prio := .dedicated) do
        let mut reading := true
        while reading do
          let chunk ← try child.stdout.read (1024 : USize) catch _ => pure ByteArray.empty
          if chunk.isEmpty then
            reading := false
          else
            let lvl := levelMilliFromPcmChunk chunk
            levelMilliRef.set lvl
            let curPcm ← pcmRef.get
            let remain := if maxBytes > curPcm.size then maxBytes - curPcm.size else 0
            if remain == 0 then
              maxReachedRef.set true
              reading := false
              try child.kill catch _ => pure ()
            else
              let slice := if chunk.size ≤ remain then chunk else chunk.extract 0 remain
              pcmRef.set (curPcm ++ slice)
              if slice.size == remain then
                maxReachedRef.set true
                reading := false
                try child.kill catch _ => pure ()
        runningRef.set false
      -- Give the recorder a brief moment to fail fast if PipeWire/PulseAudio has no source.
      IO.sleep 40
      let exited? ← try child.tryWait catch _ => pure (some 1)
      let gotBytes := (← pcmRef.get).size
      if let some rc := exited? then
        if rc != 0 && gotBytes == 0 then
          runningRef.set false
          try discard <| IO.wait readerTask catch _ => pure ()
          lastErr := s!"{recName} exited with status {rc}"
          continue
      let proc : VoiceRecorderProc := {
        recorder := recName
        startedAtMs := nowMs
        maxBytes := maxBytes
        child? := some child
        readerTask? := some readerTask
        pcmRef := pcmRef
        levelMilliRef := levelMilliRef
        runningRef := runningRef
        maxReachedRef := maxReachedRef
      }
      voiceRecorderMutex.atomically do set (some proc)
      return .ok (.obj #[("started_at", JVal.nat nowMs), ("recorder", .str recName)])
    catch e =>
      lastErr := s!"{recName}: {e}"
  return .error s!"no_device: No microphone was found ({lastErr})."

private def pollVoiceRecorderLevel : IO JVal := do
  let rec? ← voiceRecorderMutex.atomically do get
  match rec? with
  | none =>
    return .obj #[
      ("level", formatMilliJson 0),
      ("bytes", JVal.nat 0),
      ("running", .bool false),
      ("max_reached", .bool false)
    ]
  | some r =>
    let lvl ← r.levelMilliRef.get
    let bytes := (← r.pcmRef.get).size
    let running ← r.runningRef.get
    let maxReached ← r.maxReachedRef.get
    return .obj #[
      ("level", formatMilliJson lvl),
      ("bytes", JVal.nat bytes),
      ("running", .bool running),
      ("max_reached", .bool maxReached)
    ]

private def stopVoiceRecorder : IO (Except String JVal) := do
  let rec? ← voiceRecorderMutex.atomically do
    let cur ← get
    set (none : Option VoiceRecorderProc)
    return cur
  match rec? with
  | none => return .error "empty: No active recording."
  | some r =>
    stopVoiceRecorderProc (some r)
    let pcm ← r.pcmRef.get
    let alignedBytes := pcm.size - (pcm.size % 2)
    if alignedBytes == 0 then
      return .ok (.obj #[
        ("wav_base64", .str ""),
        ("duration_secs", formatMilliJson 0),
        ("bytes", JVal.nat 0)
      ])
    let wav := encodePcm16MonoWav pcm
    let durMilli := (alignedBytes * 1000) / (voiceRecorderSampleRate * 2)
    return .ok (.obj #[
      ("wav_base64", .str (OrbBin.PosixExt.base64Encode wav)),
      ("duration_secs", formatMilliJson durMilli),
      ("bytes", JVal.nat wav.size)
    ])

private def cancelVoiceRecorder : IO Bool := do
  let rec? ← voiceRecorderMutex.atomically do
    let cur ← get
    set (none : Option VoiceRecorderProc)
    return cur
  match rec? with
  | none => return false
  | some r =>
    stopVoiceRecorderProc (some r)
    return true

/-! ### Local CLI Agent Discovery, Execution & Skills Sync -/

private def candidateAgentBinDirs (homeDir : String) : Array String :=
  let h := homeDir.trimAscii.toString
  let userDirs :=
    if h.isEmpty then #[]
    else #[
      s!"{h}/.local/bin",
      s!"{h}/.opencode/bin",
      s!"{h}/.nix-profile/bin",
      s!"{h}/.local/state/nix/profile/bin",
      s!"{h}/.cargo/bin",
      s!"{h}/.bun/bin",
      s!"{h}/.npm-global/bin",
      s!"{h}/bin"
    ]
  userDirs ++ #["/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

private def resolveAgentExecutable? (homeDir : String) (binName : String) (override? : Option String) : IO (Option String) := do
  if let some ov := override? then
    let clean := ov.trimAscii.toString
    if !clean.isEmpty then
      let st ← OrbBin.PosixExt.statPath clean
      if st.exists_ && (st.isReg || st.isSymlink) then
        return some clean
      return none
  let pathEnv := ((← IO.getEnv "PATH").getD "").splitOn ":" |>.filter (fun s => !s.trimAscii.toString.isEmpty)
  let userEnv := ((← IO.getEnv "USER").getD "").trimAscii.toString
  let nixUserDirs := if userEnv.isEmpty then #[] else #[s!"/etc/profiles/per-user/{userEnv}/bin"]
  let searchDirs := pathEnv.toArray ++ nixUserDirs ++ candidateAgentBinDirs homeDir
  for d in searchDirs do
    let cand := (System.FilePath.mk d.trimAscii.toString / binName).toString
    if (← System.FilePath.pathExists cand) then
      let st ← OrbBin.PosixExt.statPath cand
      if st.exists_ && !st.isDir then
        return some cand
  return none

private def localHarnessSpecs : Array (String × String × String × Bool × String) := #[
  ("claudecode", "Claude Code", "claude", true, "npm install -g @anthropic-ai/claude-code"),
  ("codex", "Codex", "codex", false, "npm install -g @openai/codex"),
  ("grok", "Grok", "grok", false, "Install the Grok CLI in ~/.local/bin or /opt/homebrew/bin"),
  ("pi", "Pi", "pi", true, "bun add -g @mariozechner/pi-coding-agent"),
  ("opencode", "OpenCode", "opencode", true, "curl -fsSL https://opencode.ai/install | bash"),
  ("antigravity", "Antigravity CLI", "agy", false, "Install Google Antigravity (`agy`)"),
  ("vibe", "Mistral Vibe", "vibe", true, "uv tool install mistral-vibe")
]

private def probeCachedAgentVersion (binPath : String) (force : Bool) : IO (Option String) := do
  let canon ← try pure (← IO.FS.realPath binPath).toString catch _ => pure binPath
  let meta? ← try pure (some (← System.FilePath.metadata canon)) catch _ => pure none
  let nowMs ← IO.monoMsNow
  if !force then
    if let some m := meta? then
      let hit? ← agentVersionCache.atomically do
        let arr ← get
        return arr.find? fun e =>
          e.canonPath == canon && e.byteSize == m.byteSize &&
          e.mtimeSec == m.modified.sec && e.mtimeNsec == m.modified.nsec &&
          nowMs - e.cachedMs < 900000
      if let some hit := hit? then
        return hit.version?
  let verOut? ← readCommandStdout? binPath #["--version"]
  let verFirst := (verOut?.map fun v => ((v.splitOn "\n").head?.getD v).trimAscii.toString).filter (!·.isEmpty)
  if let some m := meta? then
    let entry : AgentVersionCacheEntry := {
      canonPath := canon
      byteSize := m.byteSize
      mtimeSec := m.modified.sec
      mtimeNsec := m.modified.nsec
      cachedMs := nowMs
      version? := verFirst
    }
    agentVersionCache.atomically do
      let arr ← get
      let kept := arr.filter (fun e => e.canonPath != canon)
      let bounded := if kept.size ≥ 32 then kept.extract (kept.size - 31) kept.size else kept
      set (bounded.push entry)
  return verFirst

private def scanLocalAgents (st : LocaldState) (overridesObj : JVal) (force : Bool := false) : IO (Array JVal) := do
  let tasks ← localHarnessSpecs.mapM fun (hid, _label, defaultBin, planSup, _instr) =>
    IO.asTask do
      let ov? := overridesObj.fieldStr? hid
      let resolved? ← resolveAgentExecutable? st.homeDir defaultBin ov?
      match resolved? with
      | none =>
        return JVal.obj #[
          ("id", .str hid),
          ("bin", .str defaultBin),
          ("path", .null),
          ("version", .null),
          ("installed", .bool false),
          ("plan_supported", .bool planSup)
        ]
      | some binPath =>
        let verFirst ← probeCachedAgentVersion binPath force
        return JVal.obj #[
          ("id", .str hid),
          ("bin", .str defaultBin),
          ("path", .str binPath),
          ("version", match verFirst with | some v => .str v | none => .null),
          ("installed", .bool true),
          ("plan_supported", .bool planSup)
        ]
  let mut rows : Array JVal := Array.mkEmpty tasks.size
  for t in tasks do
    match t.get with
    | .ok row => rows := rows.push row
    | .error _ => pure ()
  return rows

/-! ### Local Skills Inspection & Sync (`local_skills_status` / `local_skills_sync`) -/

private def skillHarnessDisplayNames : Array (String × String) := #[
  ("claudecode", "Claude Code"),
  ("codex", "Codex"),
  ("antigravity", "Antigravity"),
  ("opencode", "OpenCode"),
  ("grok", "Grok"),
  ("vibe", "Mistral Vibe")
]

private def countLines (s : String) : Nat :=
  if s.isEmpty then 0 else (s.splitOn "\n").length

private def unquoteSkillYaml (raw : String) : String :=
  let v := raw.trimAscii.toString
  if v.length ≥ 2 && ((v.startsWith "\"" && v.endsWith "\"") || (v.startsWith "'" && v.endsWith "'")) then
    (((v.drop 1).dropEnd 1).toString).trimAscii.toString
  else
    v

/-- Parse `metadata.sandboxed.audience` and `metadata.sandboxed.scope` from `SKILL.md` YAML frontmatter. -/
private def parseSandboxedSkillMeta (markdown : String) : Option (Array String) × Option String := Id.run do
  let text := (markdown.replace "\r\n" "\n").replace "\uFEFF" ""
  if !text.startsWith "---\n" then
    return (none, none)
  let rest := (text.drop 4).toString
  let lines := rest.splitOn "\n"
  let mut yaml : Array String := #[]
  let mut closed := false
  for line in lines do
    if !closed then
      if line == "---" then closed := true
      else yaml := yaml.push line
  if !closed then
    return (none, none)
  let indentOf (s : String) : Nat := s.length - s.trimAsciiStart.toString.length
  let mut audience? : Option (Array String) := none
  let mut scope? : Option String := none
  let mut metaIndent? : Option Nat := none
  let mut sandIndent? : Option Nat := none
  let mut i : Nat := 0
  while i < yaml.size do
    let line := yaml[i]!
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty || trimmed.startsWith "#" then
      i := i + 1
      continue
    let ind := indentOf line
    if let some si := sandIndent? then
      if ind ≤ si then sandIndent? := none
    if let some mi := metaIndent? then
      if ind ≤ mi then
        metaIndent? := none
        sandIndent? := none
    if metaIndent?.isNone then
      if trimmed == "metadata:" then metaIndent? := some ind
      i := i + 1
      continue
    if sandIndent?.isNone then
      if trimmed == "sandboxed:" then sandIndent? := some ind
      i := i + 1
      continue
    if trimmed.startsWith "audience:" then
      let val := ((trimmed.drop 9).toString).trimAscii.toString
      if val.isEmpty then
        let mut items : Array String := #[]
        let mut j := i + 1
        while j < yaml.size do
          let t := yaml[j]!.trimAscii.toString
          if t.startsWith "-" then
            let item := unquoteSkillYaml ((t.drop 1).toString)
            if !item.isEmpty then items := items.push item
            j := j + 1
          else if t.isEmpty then
            j := j + 1
          else
            break
        audience? := some items
        i := j
        continue
      else
        let inner :=
          if val.startsWith "[" && val.endsWith "]" && val.length ≥ 2 then
            ((val.drop 1).dropEnd 1).toString
          else val
        let items := (inner.splitOn ",").toArray.filterMap fun part =>
          let u := unquoteSkillYaml part
          if u.isEmpty then none else some u
        audience? := some items
    else if trimmed.startsWith "scope:" then
      let v := unquoteSkillYaml ((trimmed.drop 6).toString)
      if !v.isEmpty then scope? := some v
    i := i + 1
  return (audience?, scope?)

private def effectiveSkillAudience (explicit? : Option (Array String)) (content : String) : Array String :=
  let raw := match explicit? with
    | some xs => xs
    | none => (parseSandboxedSkillMeta content).1.getD #["mission", "local"]
  raw.filterMap fun a =>
    let clean := a.trimAscii.toString.toLower
    if clean.isEmpty then none else some clean

private def isManagedSkillDir (dir : System.FilePath) : IO Bool := do
  if ← (dir / ".managed-by-orb-skills").pathExists then return true
  (dir / ".managed-by-agent-skills-repo").pathExists

private def normalizeSkillBody (s : String) : String :=
  ((s.replace "\r\n" "\n").replace "\uFEFF" "").trimAscii.toString

private structure CanonicalSkillEntry where
  name          : String
  content       : String
  files         : Array (String × ByteArray × Bool)
  copyDir?      : Option System.FilePath
  inLibrary     : Bool
  isIdentity    : Bool
  audience      : Array String
  scope?        : Option String
  desiredLocal  : Bool
  deriving Inhabited

private def sanitizedDesiredSkillFiles (entry : CanonicalSkillEntry) : Array (String × ByteArray × Bool) := Id.run do
  let mut out : Array (String × ByteArray × Bool) := #[]
  for (rawRel, rfBytes, isBin) in entry.files do
    if let some cleanRel := isSafeRelSubpath rawRel then
      if !isSecretRelPath cleanRel && cleanRel != "SKILL.md" &&
         cleanRel != ".managed-by-orb-skills" && cleanRel != ".managed-by-agent-skills-repo" then
        if let some idx := out.findIdx? (fun (r, _, _) => r == cleanRel) then
          out := out.set! idx (cleanRel, rfBytes, isBin)
        else
          out := out.push (cleanRel, rfBytes, isBin)
  return out.qsort (fun a b => a.1 < b.1)

private def shouldSetExecutableSkillFile (cleanRel : String) (rfBytes : ByteArray) : Bool :=
  cleanRel.startsWith "scripts/" ||
  cleanRel.startsWith "tools/" ||
  cleanRel.startsWith "bin/" ||
  cleanRel.endsWith ".sh" ||
  (rfBytes.size ≥ 2 && rfBytes.get! 0 == 0x23 && rfBytes.get! 1 == 0x21)

private partial def collectInstalledRegularSkillRels
    (curDir : System.FilePath)
    (relPrefix : String)
    (depth : Nat) : IO (Except String (Array String)) := do
  if depth > 16 then
    return .error s!"Installed skill directory exceeds maximum nesting depth (16): '{curDir}'"
  let entries ← match ← curDir.readDir.toBaseIO with
    | .ok xs => pure xs
    | .error err => return .error s!"Failed to enumerate installed skill directory '{curDir}': {err}"
  let mut out : Array String := #[]
  for e in entries do
    let fn := e.fileName
    if !fn.isEmpty && !fn.startsWith "." then
      let rel := if relPrefix.isEmpty then fn else s!"{relPrefix}/{fn}"
      if rel != "SKILL.md" then
        let st ← OrbBin.PosixExt.statPath e.path.toString
        if st.isSymlink then
          out := out.push rel
        else if st.isDir then
          match ← collectInstalledRegularSkillRels e.path rel (depth + 1) with
          | .error err => return .error err
          | .ok sub => out := out ++ sub
        else if st.isReg then
          out := out.push rel
  return .ok out

private def isInstalledSkillBundleSynced
    (sdir : System.FilePath)
    (entry : CanonicalSkillEntry) : IO Bool := do
  let md := sdir / "SKILL.md"
  let mst ← OrbBin.PosixExt.statPath md.toString
  if !mst.exists_ || !mst.isReg || mst.isSymlink then
    return false
  let existingMd ← try IO.FS.readFile md catch _ => pure ""
  if normalizeSkillBody existingMd != normalizeSkillBody entry.content then
    return false
  if entry.copyDir?.isSome then
    return true
  let wantFiles := sanitizedDesiredSkillFiles entry
  for (cleanRel, rfBytes, _) in wantFiles do
    let rfp := sdir / cleanRel
    let rst ← OrbBin.PosixExt.statPath rfp.toString
    if !rst.exists_ || !rst.isReg || rst.isSymlink then
      return false
    let .ok diskBytes ← (IO.FS.readBinFile rfp).toBaseIO
      | return false
    if diskBytes != rfBytes then
      return false
  let .ok installedRels ← collectInstalledRegularSkillRels sdir "" 0
    | return false
  for rel in installedRels do
    if !(wantFiles.any (fun (wRel, _, _) => wRel == rel)) then
      return false
  return true

private def withSkillDirFlock {α : Type} (gdir : System.FilePath) (act : IO α) : IO (Option α) := do
  let lockFp := gdir / ".orb-lib.lock"
  let lockSt ← OrbBin.PosixExt.statPath lockFp.toString
  if lockSt.isSymlink then
    return none
  let some lockFd ← acquireUiPrefsFlock lockFp.toString
    | return none
  try
    let res ← act
    OrbBin.PosixExt.closeFdRaw lockFd
    return some res
  catch e =>
    OrbBin.PosixExt.closeFdRaw lockFd
    throw e

private def installSkillEntryAtomic (gdir : System.FilePath) (entry : CanonicalSkillEntry) : IO Bool := do
  let nonce ← IO.monoNanosNow
  let sname := entry.name
  let sdir := gdir / sname
  let stageDir := gdir / s!".stage-{sname}-{nonce}"
  let prevDir := gdir / s!".prev-{sname}-{nonce}"
  try
    try IO.FS.removeDirAll stageDir catch _ => pure ()
    IO.FS.createDirAll stageDir
    if let some srcDir := entry.copyDir? then
      let srcEntries ← try srcDir.readDir catch _ => pure #[]
      for se in srcEntries do
        let fname := se.fileName
        if fname != ".git" && fname != ".DS_Store" && !fname.startsWith "." then
          let seSt ← OrbBin.PosixExt.statPath se.path.toString
          if seSt.exists_ && seSt.isReg && !seSt.isSymlink then
            let bytes ← IO.FS.readBinFile se.path
            let dstFp := stageDir / fname
            IO.FS.writeBinFile dstFp bytes
            if (seSt.mode &&& 0o111) != 0 then
              discard <| OrbBin.PosixExt.chmod dstFp.toString 0o755
    else
      IO.FS.writeFile (stageDir / "SKILL.md") entry.content
      for (cleanRel, rfBytes, _) in sanitizedDesiredSkillFiles entry do
        let rfp := stageDir / cleanRel
        if let some rp := rfp.parent then IO.FS.createDirAll rp
        IO.FS.writeBinFile rfp rfBytes
        if shouldSetExecutableSkillFile cleanRel rfBytes then
          discard <| OrbBin.PosixExt.chmod rfp.toString 0o755
    IO.FS.writeFile (stageDir / ".managed-by-orb-skills") "managed-by-orb-skills\n"
    let sdirSt ← OrbBin.PosixExt.statPath sdir.toString
    if sdirSt.isSymlink then
      IO.FS.removeFile sdir
      IO.FS.rename stageDir sdir
    else if sdirSt.exists_ then
      try IO.FS.removeDirAll prevDir catch _ => pure ()
      IO.FS.rename sdir prevDir
      try
        IO.FS.rename stageDir sdir
      catch swapErr =>
        try IO.FS.rename prevDir sdir catch _ => pure ()
        try IO.FS.removeDirAll stageDir catch _ => pure ()
        throw swapErr
      try IO.FS.removeDirAll prevDir catch _ => pure ()
    else
      IO.FS.rename stageDir sdir
    return true
  catch _ =>
    try IO.FS.removeDirAll stageDir catch _ => pure ()
    return false

private def buildCanonicalSkillCatalog (homeFp : System.FilePath) (libSkills : Array JVal) :
    IO (Array CanonicalSkillEntry × Bool) := do
  let mut entries : Array CanonicalSkillEntry := #[]
  for item in libSkills do
    if let some rawName := item.fieldStr? "name" then
      let name := rawName.trimAscii.toString
      let content := (item.fieldStr? "content").getD ""
      if validSkillIdentifier name && !content.trimAscii.toString.isEmpty then
        let explicitAud? := (item.fieldArr? "audience").map (fun xs => xs.filterMap (·.asStr?))
        let explicitScope? := (item.fieldStr? "scope").bind fun s =>
          let clean := s.trimAscii.toString
          if clean.isEmpty then none else some clean
        let (_, parsedScope?) := parseSandboxedSkillMeta content
        let aud := effectiveSkillAudience explicitAud? content
        let files := ((item.fieldArr? "files").getD #[]).filterMap fun rf => do
          let rel ← rf.fieldStr? "rel"
          match rf.fieldStr? "content_base64" with
          | some b64 =>
            let raw ← OrbBin.PosixExt.base64Decode? b64.trimAscii.toString
            return (rel, raw, true)
          | none =>
            let txt := (rf.fieldStr? "content").getD ""
            return (rel, txt.toUTF8, false)
        let entry : CanonicalSkillEntry := {
          name := name
          content := content
          files := files
          copyDir? := none
          inLibrary := true
          isIdentity := false
          audience := aud
          scope? := explicitScope?.orElse (fun _ => parsedScope?)
          desiredLocal := aud.contains "local"
        }
        if let some idx := entries.findIdx? (fun e => e.name == name) then
          entries := entries.set! idx entry
        else
          entries := entries.push entry
  let idDir := homeFp / ".config" / "sandboxed-sh" / "development-identity" / "current" / "skill"
  let idMd := idDir / "SKILL.md"
  let idSt ← OrbBin.PosixExt.statPath idMd.toString
  let mut idReady := false
  if idSt.exists_ && idSt.isReg && !idSt.isSymlink then
    let idContent ← try IO.FS.readFile idMd catch _ => pure ""
    if !idContent.trimAscii.toString.isEmpty then
      idReady := true
      let (parsedAud?, parsedScope?) := parseSandboxedSkillMeta idContent
      let aud := effectiveSkillAudience parsedAud? idContent
      if let some idx := entries.findIdx? (fun e => e.name == "development-identity") then
        let prev := entries[idx]!
        -- Keep the provisioned machine-local `development-identity` mirror installed even offline,
        -- while letting an explicit Library payload stay canonical when connected.
        entries := entries.set! idx { prev with isIdentity := true, desiredLocal := true }
      else
        entries := entries.push {
          name := "development-identity"
          content := idContent
          files := #[]
          copyDir? := some idDir
          inLibrary := false
          isIdentity := true
          audience := aud
          scope? := parsedScope?
          desiredLocal := true
        }
  return (entries, idReady)

/-! ### Local Control-Plane MCP Provisioning (`~/.orb/mcp` + Local Harness MCP Configs) -/

private def localMcpDir (homeFp : System.FilePath) : System.FilePath :=
  homeFp / ".orb" / "mcp"

private def localMcpCredentialPath (homeFp : System.FilePath) : System.FilePath :=
  localMcpDir homeFp / "credential"

private def localMcpSessionMetaPath (homeFp : System.FilePath) : System.FilePath :=
  localMcpDir homeFp / "session.json"

private def isAllowedLocalMcpApiUrl (raw : String) : Bool :=
  let u := OrbBin.PosixExt.stripTrailingSlash raw.trimAscii.toString
  isSafeHttpUrl u &&
  (u.startsWith "https://" ||
   u == "http://127.0.0.1" || u.startsWith "http://127.0.0.1:" || u.startsWith "http://127.0.0.1/" ||
   u == "http://localhost" || u.startsWith "http://localhost:" || u.startsWith "http://localhost/" ||
   u == "http://[::1]" || u.startsWith "http://[::1]:" || u.startsWith "http://[::1]/")

private def localMcpRoleCode? (raw : String) : Option UInt8 :=
  match raw.trimAscii.toString.toLower with
  | "executor"    => some 0
  | "coordinator" => some 1
  | _             => none

private def harnessMcpConfigRel? (hid : String) : Option String :=
  match hid with
  | "claudecode"  => some ".claude.json"
  | "codex"       => some ".codex/config.toml"
  | "antigravity" => some ".gemini/config/mcp_config.json"
  | "opencode"    => some ".config/opencode/opencode.json"
  | _             => none

private def isHarnessMcpTargetPresent (homeFp : System.FilePath) (hid : String) : IO Bool := do
  match hid with
  | "claudecode"  =>
    if ← (homeFp / ".claude").pathExists then return true
    (homeFp / ".claude.json").pathExists
  | "codex"       => (homeFp / ".codex").pathExists
  | "antigravity" => (homeFp / ".gemini").pathExists
  | "opencode"    => (homeFp / ".config" / "opencode").pathExists
  | _             => pure false

private def isValidRegularNonSymlink (fp : System.FilePath) : IO Bool := do
  let st ← OrbBin.PosixExt.statPath fp.toString
  return st.exists_ && st.isReg && !st.isSymlink

private def resolveSandboxedMcpBin? (st : LocaldState) (homeFp : System.FilePath) : IO (Option String) := do
  if let some ov ← IO.getEnv "SANDBOXED_MCP_BIN" then
    let clean := ov.trimAscii.toString
    if !clean.isEmpty then
      let ovFp := System.FilePath.mk clean
      if ← isValidRegularNonSymlink ovFp then
        return some ovFp.toString
  let appPathStr ← try (·.toString) <$> IO.appPath catch _ => pure ""
  let sibling? : Option System.FilePath :=
    if appPathStr.isEmpty then none
    else ((System.FilePath.mk appPathStr).parent).map (· / "sandboxed-mcp")
  let candidates : Array System.FilePath :=
    if !st.homeDir.trimAscii.toString.isEmpty then
      let base := #[homeFp / ".local" / "bin" / "sandboxed-mcp"]
      match sibling? with | some sb => base.push sb | none => base
    else
      let appRootInstalled :=
        appPathStr.startsWith "/Applications/" ||
        appPathStr.startsWith "/usr/" ||
        appPathStr.startsWith (homeFp / "Applications").toString
      let sysPaths : Array System.FilePath := #[
        System.FilePath.mk "/Applications/Orb.app/Contents/MacOS/sandboxed-mcp",
        homeFp / ".local" / "bin" / "sandboxed-mcp",
        System.FilePath.mk "/usr/local/bin/sandboxed-mcp",
        System.FilePath.mk "/opt/homebrew/bin/sandboxed-mcp"
      ]
      match sibling? with
      | none => sysPaths
      | some sb => if appRootInstalled then #[sb] ++ sysPaths else sysPaths.push sb
  for cand in candidates do
    if ← isValidRegularNonSymlink cand then
      return some cand.toString
  return none

private structure LocalMcpCredentialState where
  ready         : Bool
  hasToken      : Bool
  storedApiUrl  : String
  targetApiUrl  : String
  sessionId?    : Option String
  role          : String
  hardExpiresAt : UInt64
  deriving Inhabited

private def persistLocalMcpSession (homeFp : System.FilePath) (sessObj : JVal) : IO (Except String Unit) := do
  let token := ((sessObj.fieldStr? "token").getD "").trimAscii.toString
  if !token.startsWith "mcp1." then
    return .error "External MCP credential must begin with `mcp1.`"
  let apiUrl := normalizeEndpointKey ((sessObj.fieldStr? "api_url").getD "")
  if !isAllowedLocalMcpApiUrl apiUrl then
    return .error "External MCP session requires an HTTPS or loopback Core URL"
  let roleStr := (((sessObj.fieldStr? "role").getD "coordinator").trimAscii.toString).toLower
  if (localMcpRoleCode? roleStr).isNone then
    return .error "External MCP session role must be `coordinator` or `executor`"
  let expiresAt := (sessObj.fieldUInt64? "expires_at").getD 0
  let hardExpiresAt := (sessObj.fieldUInt64? "hard_expires_at").getD expiresAt
  if hardExpiresAt == 0 then
    return .error "External MCP session is missing `hard_expires_at`"
  let sessionId? := (sessObj.fieldStr? "session_id").bind OrbBin.PosixExt.parseUuidCanonical?
  let dir := localMcpDir homeFp
  if let .error e ← OrbBin.PosixExt.ensurePrivateDir0700 dir then
    return .error e
  let credFp := localMcpCredentialPath homeFp
  if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 credFp (token ++ "\n").toUTF8 then
    return .error e
  let metaJv : JVal := .obj #[
    ("api_url", .str apiUrl),
    ("session_id", match sessionId? with | some sid => .str sid | none => .null),
    ("role", .str roleStr),
    ("expires_at", JVal.uint64 expiresAt),
    ("hard_expires_at", JVal.uint64 hardExpiresAt)
  ]
  let metaFp := localMcpSessionMetaPath homeFp
  if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 metaFp (OrbBin.Json.renderPretty metaJv ++ "\n").toUTF8 then
    return .error e
  return .ok ()

private def inspectLocalMcpCredential
    (homeFp : System.FilePath)
    (requestedApiUrl? : Option String) : IO LocalMcpCredentialState := do
  let nowSec ← OrbBin.PosixExt.nowEpoch
  let credFp := localMcpCredentialPath homeFp
  let metaFp := localMcpSessionMetaPath homeFp
  let credSt ← OrbBin.PosixExt.statPath credFp.toString
  let metaSt ← OrbBin.PosixExt.statPath metaFp.toString
  let credRaw ←
    if credSt.exists_ && credSt.isReg && !credSt.isSymlink then
      try IO.FS.readFile credFp catch _ => pure ""
    else pure ""
  let credTrim := credRaw.trimAscii.toString
  let hasPrefix := credTrim.startsWith "mcp1."
  let isPriv0600 : UInt8 :=
    if credSt.exists_ && credSt.isReg && !credSt.isSymlink && credSt.ownedByEuid &&
       (credSt.mode &&& 0o777) == 0o600 && hasPrefix && !metaSt.isSymlink then 1 else 0
  let metaJv : JVal ←
    if metaSt.exists_ && metaSt.isReg && !metaSt.isSymlink then
      let mraw ← try IO.FS.readFile metaFp catch _ => pure ""
      pure ((OrbBin.Json.parse mraw).toOption.getD (.obj #[]))
    else pure (.obj #[])
  let storedApi := normalizeEndpointKey ((metaJv.fieldStr? "api_url").getD "")
  let targetApi := match requestedApiUrl? with
    | some reqUrl => normalizeEndpointKey reqUrl
    | none        => storedApi
  let roleStr := (((metaJv.fieldStr? "role").getD "coordinator").trimAscii.toString).toLower
  let roleCode : UInt8 := (localMcpRoleCode? roleStr).getD 255
  let hardExp := (metaJv.fieldUInt64? "hard_expires_at").getD 0
  let sessionId? := (metaJv.fieldStr? "session_id").bind OrbBin.PosixExt.parseUuidCanonical?
  let sameEp : UInt8 :=
    if isAllowedLocalMcpApiUrl targetApi && !storedApi.isEmpty && storedApi == targetApi then 1 else 0
  let gateOk :=
    OrbLocald.Spec.verifyLocalMcpCredentialReuse isPriv0600 sameEp roleCode nowSec hardExp == 1
  return {
    ready := gateOk
    hasToken := hasPrefix
    storedApiUrl := storedApi
    targetApiUrl := targetApi
    sessionId? := sessionId?
    role := if roleCode == 0 then "executor" else "coordinator"
    hardExpiresAt := hardExp
  }

private def expectedLocalMcpArgs (apiUrl : String) (credPath : System.FilePath) (role : String) : Array String :=
  #["--api-url", apiUrl, "--token-file", credPath.toString, "--profile", role]

private def isOrbManagedMcpCommand (cmdStr : String) : Bool :=
  let clean := cmdStr.trimAscii.toString
  clean == "sandboxed-mcp" || clean.endsWith "/sandboxed-mcp" || clean.endsWith "\\sandboxed-mcp"

private def renderCodexSandboxedTomlBlock (binPath : String) (srvArgs : Array String) : Array String :=
  let argsRendered := "[" ++ String.intercalate ", " (srvArgs.toList.map OrbBin.Json.escapeJsonString) ++ "]"
  #[
    "[mcp_servers.sandboxed]",
    s!"command = {OrbBin.Json.escapeJsonString binPath}",
    s!"args = {argsRendered}",
    "startup_timeout_sec = 30",
    "tool_timeout_sec = 60",
    "enabled = true"
  ]

private def isTomlSectionHeader (line : String) : Bool :=
  let t := line.trimAscii.toString
  t.startsWith "[" && t.endsWith "]" && !(t.contains '=')

private def trimTrailingEmptyLines (xs : Array String) : Array String := Id.run do
  let mut endIdx := xs.size
  while endIdx > 0 && xs[endIdx - 1]!.trimAscii.toString.isEmpty do
    endIdx := endIdx - 1
  return xs.extract 0 endIdx

private def checkHarnessMcpSynced
    (homeFp : System.FilePath)
    (hid binPath : String)
    (srvArgs : Array String) : IO Bool := do
  let some rel := harnessMcpConfigRel? hid | return false
  let cfgFp := homeFp / rel
  let st ← OrbBin.PosixExt.statPath cfgFp.toString
  if !st.exists_ || !st.isReg || st.isSymlink then
    return false
  let raw ← try IO.FS.readFile cfgFp catch _ => return false
  if hid == "antigravity" || hid == "claudecode" then
    let .ok root := OrbBin.Json.parse raw | return false
    let expected := JVal.obj #[("command", .str binPath), ("args", .arr (srvArgs.map .str))]
    return ((root.field? "mcpServers").bind (·.field? "sandboxed")) == some expected
  else if hid == "opencode" then
    let .ok root := OrbBin.Json.parse raw | return false
    let some sb := (root.field? "mcp").bind (·.field? "sandboxed") | return false
    let wantCmd := (#[binPath] ++ srvArgs).map JVal.str
    return sb.fieldStr? "type" == some "local" &&
           sb.fieldBool? "enabled" == some true &&
           sb.field? "command" == some (.arr wantCmd)
  else if hid == "codex" then
    let norm := (raw.replace "\r\n" "\n").splitOn "\n" |>.toArray
    let some sIdx := norm.findIdx? (fun l => l.trimAscii.toString == "[mcp_servers.sandboxed]")
      | return false
    let mut eIdx := sIdx + 1
    while eIdx < norm.size && !isTomlSectionHeader norm[eIdx]! do
      eIdx := eIdx + 1
    let sec := trimTrailingEmptyLines (norm.extract sIdx eIdx)
    return sec == renderCodexSandboxedTomlBlock binPath srvArgs
  else
    return false

private def syncJsonMcpServersConfig
    (cfgFp : System.FilePath)
    (binPath : String)
    (srvArgs : Array String)
    (replaceUnmanaged : Bool) : IO Bool := do
  let st ← OrbBin.PosixExt.statPath cfgFp.toString
  if st.isSymlink then return false
  if let some p := cfgFp.parent then
    let pst ← OrbBin.PosixExt.statPath p.toString
    if pst.isSymlink then return false
  let existingRaw ←
    if st.exists_ && st.isReg then
      try IO.FS.readFile cfgFp catch _ => return false
    else pure ""
  let trimmed := existingRaw.trimAscii.toString
  let root ←
    if trimmed.isEmpty then
      pure (JVal.obj #[])
    else
      match OrbBin.Json.parse trimmed with
      | .ok v =>
        if v.asObj?.isSome then pure v else return false
      | .error _ => return false
  let servers ←
    match root.field? "mcpServers" with
    | none => pure (JVal.obj #[])
    | some sv =>
      if sv.asObj?.isSome then pure sv else return false
  let desired := JVal.obj #[("command", .str binPath), ("args", .arr (srvArgs.map .str))]
  if let some cur := servers.field? "sandboxed" then
    if cur == desired then return true
    let curCmd := (cur.fieldStr? "command").getD ""
    if !replaceUnmanaged && !isOrbManagedMcpCommand curCmd then
      return false
  let updated := root.setField "mcpServers" (servers.setField "sandboxed" desired)
  let rendered := (OrbBin.Json.renderPretty updated ++ "\n").toUTF8
  match ← OrbBin.PosixExt.writeAtomicPrivate0600 cfgFp rendered with
  | .ok () => return true
  | .error _ => return false

private def syncOpenCodeMcpConfig
    (cfgFp : System.FilePath)
    (binPath : String)
    (srvArgs : Array String)
    (replaceUnmanaged : Bool) : IO Bool := do
  let st ← OrbBin.PosixExt.statPath cfgFp.toString
  if st.isSymlink then return false
  if let some p := cfgFp.parent then
    let pst ← OrbBin.PosixExt.statPath p.toString
    if pst.isSymlink then return false
  let existingRaw ←
    if st.exists_ && st.isReg then
      try IO.FS.readFile cfgFp catch _ => return false
    else pure ""
  let trimmed := existingRaw.trimAscii.toString
  let root ←
    if trimmed.isEmpty then
      pure (JVal.obj #[])
    else
      match OrbBin.Json.parse trimmed with
      | .ok v =>
        if v.asObj?.isSome then pure v else return false
      | .error _ => return false
  let mcpObj ←
    match root.field? "mcp" with
    | none => pure (JVal.obj #[])
    | some mv =>
      if mv.asObj?.isSome then pure mv else return false
  let cmdArr := (#[binPath] ++ srvArgs).map JVal.str
  let desired := JVal.obj #[
    ("type", .str "local"),
    ("command", .arr cmdArr),
    ("enabled", .bool true),
    ("timeout", JVal.nat 60000)
  ]
  if let some cur := mcpObj.field? "sandboxed" then
    if cur == desired then return true
    let curCmd0 := match cur.fieldArr? "command" with
      | some xs => (xs[0]?.bind (·.asStr?)).getD ""
      | none    => (cur.fieldStr? "command").getD ""
    if !replaceUnmanaged && !isOrbManagedMcpCommand curCmd0 then
      return false
  let updated := root.setField "mcp" (mcpObj.setField "sandboxed" desired)
  let rendered := (OrbBin.Json.renderPretty updated ++ "\n").toUTF8
  match ← OrbBin.PosixExt.writeAtomicPrivate0600 cfgFp rendered with
  | .ok () => return true
  | .error _ => return false

private def syncCodexMcpConfig
    (cfgFp : System.FilePath)
    (binPath : String)
    (srvArgs : Array String)
    (replaceUnmanaged : Bool) : IO Bool := do
  let st ← OrbBin.PosixExt.statPath cfgFp.toString
  if st.isSymlink then return false
  if let some p := cfgFp.parent then
    let pst ← OrbBin.PosixExt.statPath p.toString
    if pst.isSymlink then return false
  let existingRaw ←
    if st.exists_ && st.isReg then
      try IO.FS.readFile cfgFp catch _ => return false
    else pure ""
  let desiredBlock := renderCodexSandboxedTomlBlock binPath srvArgs
  let normLines :=
    if existingRaw.trimAscii.toString.isEmpty then (#[] : Array String)
    else (existingRaw.replace "\r\n" "\n").splitOn "\n" |>.toArray
  let rebuilt : Array String ←
    match normLines.findIdx? (fun l => l.trimAscii.toString == "[mcp_servers.sandboxed]") with
    | none =>
      let base := trimTrailingEmptyLines normLines
      pure (if base.isEmpty then desiredBlock else base ++ #[""] ++ desiredBlock)
    | some sIdx =>
      let mut eIdx := sIdx + 1
      while eIdx < normLines.size && !isTomlSectionHeader normLines[eIdx]! do
        eIdx := eIdx + 1
      let curSec := trimTrailingEmptyLines (normLines.extract sIdx eIdx)
      if curSec == desiredBlock then
        return true
      let hasCmdLine := curSec.any (fun l => l.trimAscii.toString.startsWith "command")
      let mentionsSandboxedMcp := curSec.any (fun l => (l.splitOn "sandboxed-mcp").length > 1)
      if !replaceUnmanaged && hasCmdLine && !mentionsSandboxedMcp then
        return false
      let pfx := trimTrailingEmptyLines (normLines.extract 0 sIdx)
      let sfx := normLines.extract eIdx normLines.size
      let head := if pfx.isEmpty then desiredBlock else pfx ++ #[""] ++ desiredBlock
      pure (if sfx.isEmpty then head else head ++ #[""] ++ sfx)
  let rendered := (String.intercalate "\n" rebuilt.toList ++ "\n").toUTF8
  match ← OrbBin.PosixExt.writeAtomicPrivate0600 cfgFp rendered with
  | .ok () => return true
  | .error _ => return false

private def syncLocalHarnessesMcp
    (homeFp : System.FilePath)
    (binPath apiUrl role : String)
    (replaceUnmanaged : Bool) : IO (Array String) := do
  let credFp := localMcpCredentialPath homeFp
  let srvArgs := expectedLocalMcpArgs apiUrl credFp role
  let mut synced : Array String := #[]
  for hid in #["claudecode", "codex", "antigravity", "opencode"] do
    if ← isHarnessMcpTargetPresent homeFp hid then
      if let some rel := harnessMcpConfigRel? hid then
        let cfgFp := homeFp / rel
        let ok ←
          if hid == "antigravity" || hid == "claudecode" then
            syncJsonMcpServersConfig cfgFp binPath srvArgs replaceUnmanaged
          else if hid == "opencode" then
            syncOpenCodeMcpConfig cfgFp binPath srvArgs replaceUnmanaged
          else if hid == "codex" then
            syncCodexMcpConfig cfgFp binPath srvArgs replaceUnmanaged
          else pure false
        if ok then synced := synced.push hid
  return synced

private def buildLocalSkillsReport
    (st : LocaldState)
    (libSkills : Array JVal)
    (requestedApiUrl? : Option String := none)
    (libraryLoadedFlag? : Option Bool := none) : IO JVal := do
  let checkedAt := (← OrbBin.PosixExt.nowEpoch).toNat * 1000
  let envHome := (← IO.getEnv "HOME").getD "/tmp"
  let homeStr := if st.homeDir.trimAscii.toString.isEmpty then envHome else st.homeDir
  let homeFp := System.FilePath.mk homeStr
  let pyVerRaw? ← readCommandStdout? "python3" #["--version"]
  let pyVer? := pyVerRaw?.map fun v =>
    let clean := v.trimAscii.toString
    if clean.startsWith "Python " then ((clean.drop 7).toString).trimAscii.toString else clean
  let receiptFp := homeFp / ".config" / "sandboxed-sh" / "development-identity" / "current" / "receipt.json"
  let receiptJson? : Option JVal ← if ← receiptFp.pathExists then
    let raw ← try IO.FS.readFile receiptFp catch _ => pure ""
    pure (OrbBin.Json.parse raw).toOption
  else pure none
  let idFingerprint? := receiptJson?.bind (·.fieldStr? "signing_fingerprint")
  let idUpdatedAt? := receiptJson?.bind (·.fieldNat? "created_at")
  let (catalog, idSkillExists) ← buildCanonicalSkillCatalog homeFp libSkills
  let sshKeyExists ← if st.homeDir.trimAscii.toString.isEmpty then pure false else (homeFp / ".ssh" / "paloma.pub").pathExists
  let idReady := (receiptJson?.isSome && idSkillExists) || sshKeyExists
  let preflight : JVal := .obj #[
    ("python3_ready", .bool pyVer?.isSome),
    ("python3_version", match pyVer? with | some v => .str v | none => .null),
    ("pyyaml_ready", .bool true),
    ("preflight_error", .null),
    ("identity_ready", .bool idReady),
    ("identity_fingerprint", match idFingerprint? with | some fp => .str fp | none => .null),
    ("identity_updated_at", match idUpdatedAt? with | some ts => JVal.nat ts | none => .null)
  ]
  let libraryKnown := libraryLoadedFlag?.getD (!libSkills.isEmpty)
  let desiredEntries := catalog.filter (·.desiredLocal)
  let idDir := homeFp / ".config" / "sandboxed-sh" / "development-identity" / "current" / "skill"
  let sourcesJson : Array JVal := #[
    .obj #[
      ("id", .str "development-identity"),
      ("label", .str "Development Identity"),
      ("path", .str idDir.toString),
      ("exists", .bool idSkillExists),
      ("skill_count", JVal.nat (if idSkillExists then 1 else 0)),
      ("legacy", .bool false)
    ]
  ]
  let mut harnessTargets : Array JVal := #[]
  let mcpBin? ← resolveSandboxedMcpBin? st homeFp
  let credSt ← inspectLocalMcpCredential homeFp requestedApiUrl?
  let mcpCredPath := localMcpCredentialPath homeFp
  let mcpExpectedArgs := expectedLocalMcpArgs credSt.targetApiUrl mcpCredPath credSt.role
  let mut mcpSyncedHarnesses : Array String := #[]
  let mut mcpMissingHarnesses : Array String := #[]
  -- `(name, desc?, harnesses, managed, preview?, staleHarnesses, editedCopy?, removedFromLib)`
  let mut discoveredMap : Array (String × Option String × Array String × Bool × Option String × Array String × Option (String × String × String) × Bool) := #[]
  for entry in catalog do
    let desc? := extractSkillDescription entry.content
    let prev := (entry.content.take 4000).toString
    discoveredMap := discoveredMap.push (entry.name, desc?, #[], false, some prev, #[], none, false)
  let mut staleAgentsManaged : Array String := #[]
  if libraryKnown then
    let agentsDir := homeFp / ".agents" / "skills"
    let agentsSt ← OrbBin.PosixExt.statPath agentsDir.toString
    if agentsSt.exists_ && agentsSt.isDir && !agentsSt.isSymlink then
      let agentsEntries ← try agentsDir.readDir catch _ => pure #[]
      for ent in agentsEntries do
        let sname := ent.fileName
        if !sname.startsWith "." && validSkillIdentifier sname && !(desiredEntries.any (·.name == sname)) then
          let entSt ← OrbBin.PosixExt.statPath ent.path.toString
          if entSt.exists_ && entSt.isDir && !entSt.isSymlink then
            if (← isManagedSkillDir ent.path) then
              if !(staleAgentsManaged.contains sname) then
                staleAgentsManaged := staleAgentsManaged.push sname
              let md := ent.path / "SKILL.md"
              let mst ← OrbBin.PosixExt.statPath md.toString
              let content ← if mst.exists_ && mst.isReg && !mst.isSymlink then (try IO.FS.readFile md catch _ => pure "") else pure ""
              let desc? := extractSkillDescription content
              let preview? := if content.isEmpty then none else some (content.take 4000).toString
              let catEntry? := catalog.find? (fun e => e.name == sname)
              let removedHere := !(catEntry?.map (·.inLibrary) |>.getD false) && sname != "development-identity"
              if let some idx := discoveredMap.findIdx? (fun (dn, _, _, _, _, _, _, _) => dn == sname) then
                let (dn, dd, dhs, _dm, dp, dstale, dedit, drem) := discoveredMap[idx]!
                discoveredMap := discoveredMap.set! idx (dn, dd.orElse (fun _ => desc?), dhs, true, dp.orElse (fun _ => preview?), dstale, dedit, drem || removedHere)
              else
                discoveredMap := discoveredMap.push (sname, desc?, #[], true, preview?, #[], none, removedHere)
  for (hid, hname) in skillHarnessDisplayNames do
    if let some (globalRel, projectRel) := harnessSkillTargets hid then
      let gdir := homeFp / globalRel
      let existsDir ← gdir.pathExists
      let entries ← if existsDir then (try gdir.readDir catch _ => pure #[]) else pure #[]
      let mut skillCount := 0
      let mut syncedCount := 0
      let mut presentNames : Array String := #[]
      let mut outdated : Array String := #[]
      let mut staleManaged : Array String := #[]
      if libraryKnown && projectRel == ".agents/skills" then
        for sn in staleAgentsManaged do
          if !(staleManaged.contains sn) then
            staleManaged := staleManaged.push sn
      for ent in entries do
        let sname := ent.fileName
        if !sname.startsWith "." && validSkillIdentifier sname then
          let entSt ← OrbBin.PosixExt.statPath ent.path.toString
          let md := ent.path / "SKILL.md"
          let mst ← OrbBin.PosixExt.statPath md.toString
          if mst.exists_ && mst.isReg && !mst.isSymlink then
            skillCount := skillCount + 1
            presentNames := presentNames.push sname
            let content ← try IO.FS.readFile md catch _ => pure ""
            let isManaged ← if entSt.isSymlink then pure false else isManagedSkillDir ent.path
            let catEntry? := catalog.find? (fun e => e.name == sname)
            let mut staleHere := false
            let mut editHere? : Option (String × String × String) := none
            let mut removedHere := false
            match desiredEntries.find? (fun e => e.name == sname) with
            | some want =>
              let bundleSynced ← isInstalledSkillBundleSynced ent.path want
              if bundleSynced then
                syncedCount := syncedCount + 1
              else
                outdated := outdated.push sname
                staleHere := true
                if !isManaged && want.inLibrary then
                  editHere? := some (hname, ent.path.toString, content)
            | none =>
              if isManaged then
                if libraryKnown then
                  staleManaged := staleManaged.push sname
                  if !(catEntry?.map (·.inLibrary) |>.getD false) && sname != "development-identity" then
                    removedHere := true
            let desc? := extractSkillDescription content
            let preview := (content.take 4000).toString
            if let some idx := discoveredMap.findIdx? (fun (dn, _, _, _, _, _, _, _) => dn == sname) then
              let (dn, dd, dhs, dm, dp, dstale, dedit, drem) := discoveredMap[idx]!
              let nextHarnesses := if dhs.contains hid then dhs else dhs.push hid
              let nextStale := if staleHere && !dstale.contains hid then dstale.push hid else dstale
              let nextEdit := dedit.orElse (fun _ => editHere?)
              discoveredMap := discoveredMap.set! idx (dn, dd.orElse (fun _ => desc?), nextHarnesses, dm || isManaged, dp.orElse (fun _ => some preview), nextStale, nextEdit, drem || removedHere)
            else
              let initStale := if staleHere then #[hid] else #[]
              discoveredMap := discoveredMap.push (sname, desc?, #[hid], isManaged, some preview, initStale, editHere?, removedHere)
      let missing := (desiredEntries.filterMap fun e =>
        if presentNames.contains e.name then none else some e.name).qsort (· < ·)
      let mcpRel? := harnessMcpConfigRel? hid
      let mcpSupported := mcpRel?.isSome
      let mcpTargetPresent ← if mcpSupported then isHarnessMcpTargetPresent homeFp hid else pure false
      let mcpSynced ←
        match mcpBin?, credSt.ready, mcpSupported with
        | some binPath, true, true => checkHarnessMcpSynced homeFp hid binPath mcpExpectedArgs
        | _, _, _                  => pure false
      if mcpSupported && mcpTargetPresent then
        if mcpSynced then
          mcpSyncedHarnesses := mcpSyncedHarnesses.push hid
        else
          mcpMissingHarnesses := mcpMissingHarnesses.push hid
      harnessTargets := harnessTargets.push (.obj #[
        ("id", .str hid),
        ("name", .str hname),
        ("global_rel", .str s!"~/{globalRel}"),
        ("global_path", .str gdir.toString),
        ("project_rel", .str projectRel),
        ("exists", .bool existsDir),
        ("skill_count", JVal.nat skillCount),
        ("synced_count", JVal.nat syncedCount),
        ("canonical_total", JVal.nat desiredEntries.size),
        ("missing_skills", .arr (missing.map .str)),
        ("outdated_skills", .arr ((outdated.qsort (· < ·)).map .str)),
        ("stale_managed", .arr ((staleManaged.qsort (· < ·)).map .str)),
        ("mcp_supported", .bool mcpSupported),
        ("mcp_config_rel", match mcpRel? with | some r => .str s!"~/{r}" | none => .null),
        ("mcp_synced", .bool mcpSynced)
      ])
  let skillsJson : Array JVal := (discoveredMap.qsort (fun a b => a.1 < b.1)).map fun (sname, desc?, hlist, managed, prev?, staleH, edit?, removed) =>
    let catEntry? := catalog.find? (fun e => e.name == sname)
    let inLib := catEntry?.map (·.inLibrary) |>.getD false
    let isDesired := catEntry?.map (·.desiredLocal) |>.getD false
    let isId := catEntry?.map (·.isIdentity) |>.getD false
    let aud := catEntry?.map (·.audience) |>.getD #[]
    let scope? := catEntry?.bind (·.scope?)
    let origin := if inLib then "Library" else if isId then "Development Identity" else "User global"
    let editedVal : JVal := match edit? with
      | some (eh, ep, ec) => .obj #[("harness", .str eh), ("path", .str ep), ("content", .str ec)]
      | none => .null
    let sourcesVal : Array JVal :=
      if isId then #[.obj #[
        ("id", .str "development-identity"),
        ("label", .str "Development Identity"),
        ("path", .str idDir.toString),
        ("legacy", .bool false),
        ("hash", .str ""),
        ("lines", JVal.nat (match prev? with | some p => countLines p | none => 0)),
        ("content", .null),
        ("files", .arr #[])
      ]] else #[]
    .obj #[
      ("name", .str sname),
      ("description", match desc? with | some d => .str d | none => .null),
      ("origin", .str origin),
      ("source_path", if isId && !inLib then .str idDir.toString else .null),
      ("harnesses", .arr (hlist.map .str)),
      ("managed", .bool managed),
      ("content_preview", match prev? with | some p => .str p | none => .null),
      ("sources", .arr sourcesVal),
      ("in_library", .bool inLib),
      ("desired", .bool isDesired),
      ("audience", .arr (aud.map .str)),
      ("scope", match scope? with | some sc => .str sc | none => .null),
      ("stale_harnesses", .arr (staleH.map .str)),
      ("removed_from_library", .bool removed),
      ("edited_copy", editedVal),
      ("lines", JVal.nat (match prev? with | some p => countLines p | none => 0))
    ]
  let mcpNeedsToken := mcpBin?.isSome && isAllowedLocalMcpApiUrl credSt.targetApiUrl && !credSt.ready
  let mcpJson : JVal := .obj #[
    ("ready", .bool (mcpBin?.isSome && credSt.ready)),
    ("needs_token", .bool mcpNeedsToken),
    ("binary_ready", .bool mcpBin?.isSome),
    ("binary_path", match mcpBin? with | some b => .str b | none => .null),
    ("credential_path", .str mcpCredPath.toString),
    ("api_url", if credSt.targetApiUrl.isEmpty then .null else .str credSt.targetApiUrl),
    ("session_id", match credSt.sessionId? with | some sid => .str sid | none => .null),
    ("role", .str credSt.role),
    ("hard_expires_at", if credSt.hardExpiresAt > 0 then JVal.uint64 credSt.hardExpiresAt else .null),
    ("synced_harnesses", .arr (mcpSyncedHarnesses.map .str)),
    ("missing_harnesses", .arr (mcpMissingHarnesses.map .str))
  ]
  return .obj #[
    ("checked_at", JVal.nat checkedAt),
    ("home_dir", .str homeStr),
    ("preflight", preflight),
    ("mcp", mcpJson),
    ("sources", .arr sourcesJson),
    ("harnesses", .arr harnessTargets),
    ("skills", .arr skillsJson),
    ("library_known", .bool libraryKnown)
  ]

/-! ### Loopback Desktop GitHub OAuth Listener (`github_oauth_sign_in`) -/

private def percentEncodeComponent (s : String) : String := Id.run do
  let hex := "0123456789ABCDEF".toList.toArray
  let mut out := ""
  for b in s.toUTF8 do
    let isUnreserved :=
      (0x41 ≤ b && b ≤ 0x5A) || (0x61 ≤ b && b ≤ 0x7A) || (0x30 ≤ b && b ≤ 0x39) ||
      b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E
    if isUnreserved then
      out := out.push (Char.ofNat b.toNat)
    else
      let hi := hex[((b >>> 4) &&& 0x0F).toNat]!
      let lo := hex[(b &&& 0x0F).toNat]!
      out := out ++ "%" ++ String.ofList [hi, lo]
  return out

private def runGitHubDesktopOAuth (hostOs apiUrl : String) (state? : Option String) : IO (Except String JVal) := do
  let cleanBase := OrbBin.PosixExt.stripTrailingSlash apiUrl.trimAscii.toString
  if !isSafeHttpUrl cleanBase then
    return .error "Enter a valid http:// or https:// API URL first"
  let (listenFd, boundPort) ← match ← LeanSys.Posix.tcpListen "127.0.0.1" 0 4 with
    | .ok pair => pure pair
    | .error e => return .error s!"Could not start local sign-in listener: {e}"
  try
    let redirectUri := s!"http://127.0.0.1:{boundPort}/auth/callback"
    let mut startUrl := s!"{cleanBase}/api/auth/github/start?redirect={percentEncodeComponent redirectUri}"
    if let some stVal := state? then
      if !stVal.trimAscii.toString.isEmpty then
        startUrl := startUrl ++ s!"&state={percentEncodeComponent stVal.trimAscii.toString}"
    if let .error e ← runDetachedOpen hostOs #[startUrl] then
      return .error s!"Could not open browser for GitHub sign-in: {e}"
    let t0 ← IO.monoMsNow
    let deadlineMs : Nat := 180000
    let mut callbackUrl? : Option String := none
    while callbackUrl?.isNone && (← IO.monoMsNow) - t0 < deadlineMs do
      match ← LeanSys.Posix.tcpAcceptPoll listenFd 250 with
      | .error _ => pure ()
      | .ok cfd =>
        try
          match ← LeanSys.Http.readHttpRequestFromFd cfd none 5000 with
          | .error _ => pure ()
          | .ok req =>
            if req.path.startsWith "/auth/callback" then
              let html :=
                "<!doctype html><html><head><meta charset=\"utf-8\"><title>Orb Sign-In</title>" ++
                "<style>body{font-family:-apple-system,system-ui,sans-serif;background:#111;color:#eee;display:grid;place-items:center;height:100vh;margin:0}</style></head>" ++
                "<body><div><h2>Signed in to Orb</h2><p>You can close this tab and return to Orb.</p></div></body></html>"
              let body := html.toUTF8
              let head :=
                s!"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.size}\r\nConnection: close\r\n\r\n"
              discard <| LeanSys.Posix.writeAll cfd (head.toUTF8 ++ body) false
              callbackUrl? := some s!"http://127.0.0.1:{boundPort}{req.path}"
            else
              let head := "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
              discard <| LeanSys.Posix.writeAll cfd head.toUTF8 false
        finally
          discard <| LeanSys.Posix.closeFd cfd
    match callbackUrl? with
    | some u => return .ok (.str u)
    | none => return .error "GitHub sign-in timed out before completing in the browser."
  finally
    discard <| LeanSys.Posix.closeFd listenFd

/-- Parse an origin URL (`https://host[:port][/pfx]` or bracketed IPv6 `https://[::1][:port][/pfx]`)
    into `(isTls, bareHost, port, pathPrefix)`. -/
def parseOriginHostPort (raw : String) : Option (Bool × String × UInt16 × String) :=
  let (isTls, rest) :=
    if raw.startsWith "https://" then (true, (raw.drop 8).toString)
    else if raw.startsWith "http://" then (false, (raw.drop 7).toString)
    else (false, "")
  if rest.isEmpty then none
  else
    let defPort : UInt16 := if isTls then 443 else 80
    let parts := rest.splitOn "/"
    let hostPort := parts.head?.getD ""
    let tail := String.intercalate "/" (parts.drop 1)
    let pfx := if tail.isEmpty then "" else "/" ++ tail
    if hostPort.startsWith "[" then
      match hostPort.splitOn "]" with
      | [brack, afterBrack] =>
        let ipv6 := (brack.drop 1).toString
        if !ipv6.contains ':' || !OrbNetLeaf.TlsHttp.isValidBareHost ipv6 then none
        else if afterBrack.isEmpty then
          some (isTls, ipv6, defPort, pfx)
        else if afterBrack.startsWith ":" then
          match LeanSys.Http.parseStrictContentLength? (afterBrack.drop 1).toString with
          | some p => if 1 ≤ p && p ≤ 65535 then some (isTls, ipv6, p.toUInt16, pfx) else none
          | none => none
        else none
      | _ => none
    else
      match hostPort.splitOn ":" with
      | [h] =>
        if !OrbNetLeaf.TlsHttp.isValidBareHost h then none
        else some (isTls, h, defPort, pfx)
      | [h, pStr] =>
        if !OrbNetLeaf.TlsHttp.isValidBareHost h then none
        else
          match LeanSys.Http.parseStrictContentLength? pStr with
          | some p => if 1 ≤ p && p ≤ 65535 then some (isTls, h, p.toUInt16, pfx) else none
          | none => none
      | _ => none

/-- Synchronize a `LocalOriginEntry` snapshot (`sequence = 1` at launch, `sequence = 2+` at completion)
    to Core's `POST /api/control/local-origins` endpoint so Turn 2+ follow-ups, `/btw`, and mobile clients
    observe local-origin missions without blocking local launch latency. -/
private def syncLocalOriginToCore (stRef : IO.Ref LocaldState) (missionId : String) (apiUrlRaw : String) (tokenRaw : String) : Nat → IO Unit
  | 0 => pure ()
  | remainingPasses + 1 => do
  let tok := tokenRaw.trimAscii.toString
  let apiUrl := apiUrlRaw.trimAscii.toString
  let normEp := normalizeEndpointKey apiUrl
  if tok.isEmpty || missionId.isEmpty || !apiUrl.startsWith "https://" then
    return ()
  let clientUuid ← ensureMachineId stRef
  let fallbackRunUuid ← randomUuidV4
  let claimedRow? ← stRef.modifyGet fun s =>
    if s.syncingOriginIds.contains missionId || s.unsupportedOriginSyncEndpoints.contains normEp then
      (none, s)
    else
      match s.localOrigins.find? (fun r => r.id == missionId) with
      | none => (none, s)
      | some r0 =>
        if !r0.localSyncPending || r0.ackedSeq >= r0.syncSeq then
          (none, s)
        else if r0.project.trimAscii.toString.isEmpty then
          let nextRows := s.localOrigins.map fun r =>
            if r.id == missionId && !r.syncLocalOnly then { r with syncLocalOnly := true, syncError := none } else r
          (none, { s with localOrigins := nextRows })
        else
          let assignedRunId := if r0.runId.isEmpty then fallbackRunUuid else r0.runId
          let rClaimed := { r0 with runId := assignedRunId }
          let nextRows := s.localOrigins.map fun r => if r.id == missionId then rClaimed else r
          (some rClaimed, { s with localOrigins := nextRows, syncingOriginIds := s.syncingOriginIds.push missionId })
  let some row := claimedRow?
    | return ()
  let mut shouldRetryNext := false
  try
    let st ← stRef.get
    let runUuid := row.runId
    let cleanFolder := ((row.folder.getD "").trimAscii.toString.dropWhile (· == '/')).dropEndWhile (· == '/') |>.toString
    -- Folder tags and the device label other clients show (`docs/client-placement-device.md`).
    let folderTags := row.tags.filter (fun t =>
      (t.startsWith "orb-folder:" && t.length ≤ 1024) || (t.startsWith "client-device-label:" && t.length ≤ 128))
    let validEffort? : Option String :=
      match row.modelEffort with
      | none => none
      | some eff =>
        let ok :=
          if row.backend == "antigravity" then eff == "low" || eff == "medium" || eff == "high"
          else if row.backend == "codex" || row.backend == "claudecode" then
            eff == "low" || eff == "medium" || eff == "high" || eff == "xhigh" || eff == "max"
          else false
        if ok then some eff else none
    let mut originFields : Array (String × JVal) := #[
      ("id", .str row.id),
      ("run_id", .str runUuid),
      ("client_id", .str clientUuid),
      ("title", .str row.title),
      ("project", .str row.project),
      ("folder", .str cleanFolder),
      ("backend", .str row.backend),
      ("model", match row.modelOverride with | some m => (if m.isEmpty then .null else .str m) | none => .null),
      ("cwd", .str row.workingDirectory),
      ("prompt", .str (if row.rawPrompt.isEmpty then row.deliveredPrompt else row.rawPrompt)),
      ("created_at", .str (if row.createdAt.isEmpty then "1970-01-01T00:00:00Z" else row.createdAt)),
      ("tags", .arr (folderTags.map .str))
    ]
    if let some eff := validEffort? then
      originFields := originFields.push ("effort", .str eff)
    if row.backend == "codex" then
      if let some stTier := row.serviceTier then
        if stTier == "flex" || stTier == "priority" then
          originFields := originFields.push ("service_tier", .str stTier)
      if let some cy := row.cyberAccess then
        if !cy.isEmpty then
          originFields := originFields.push ("cyber_access", .str cy)
    let sentSeq := row.syncSeq
    let sentStatus :=
      if row.status == "active" || row.status == "awaiting_user" || row.status == "failed" || row.status == "interrupted" then
        row.status
      else
        "awaiting_user"
    let snapPayload : JVal := .obj #[
      ("origin", .obj originFields),
      ("sequence", JVal.uint64 sentSeq),
      ("text", .str row.syncText),
      ("status", .str sentStatus),
      ("error", match row.statusMessage with | some e => .str e | none => .null)
    ]
    let reqBody := (renderCompact snapPayload).toUTF8
    let reqHdrs : Array (String × String) := #[
      ("Authorization", s!"Bearer {tok}"),
      ("Content-Type", "application/json")
    ]
    let origins := candidateOriginsFor apiUrl
    let mut succeeded := false
    let mut rejected409 := false
    let mut unsupportedRoute := false
    let mut lastErr? : Option String := none
    for orig in origins do
      if !succeeded && !rejected409 && !unsupportedRoute then
        if let some (true, host, port, pfx) := parseOriginHostPort orig then
          let relPath := pfx ++ "/api/control/local-origins"
          let res ←
            match st.h2Pool? with
            | some pool =>
              match ← pool.request 1 "POST" host port relPath reqHdrs reqBody (2 * 1024 * 1024) true 8000 15000 with
              | .ok pooled => pure (.ok pooled.response)
              | .error e => pure (.error e)
            | none =>
              OrbNetLeaf.TlsHttp.httpsRequest "POST" host port relPath reqHdrs reqBody (2 * 1024 * 1024) true 15000
          match res with
          | .ok up =>
            if 200 ≤ up.status && up.status < 300 then
              succeeded := true
            else if up.status == 404 || up.status == 405 || up.status == 501 then
              unsupportedRoute := true
            else if up.status == 409 then
              rejected409 := true
              let det := ((String.fromUTF8? up.body).getD "").trimAscii.toString.take 240 |>.toString
              lastErr? := some s!"Core synchronization refused (409): {det}"
            else
              let det := ((String.fromUTF8? up.body).getD "").trimAscii.toString.take 240 |>.toString
              lastErr? := some s!"Core synchronization failed ({up.status}): {det}"
          | .error _ =>
            pure ()
    let notifyPayload : JVal := .obj #[("id", .str missionId)]
    if succeeded then
      let stUpd ← stRef.modifyGet fun s =>
        let nextRows := s.localOrigins.map fun r =>
          if r.id == missionId then
            let nextAck := if sentSeq > r.ackedSeq then sentSeq else r.ackedSeq
            let stillPending := r.localRunActive || nextAck < r.syncSeq
            { r with
              runId := if r.runId.isEmpty then runUuid else r.runId
              ackedSeq := nextAck
              localSyncPending := stillPending
              syncLocalOnly := false
              syncError := none }
          else r
        let s' := ({ s with localOrigins := nextRows }).enqueueNamedEvent "orb-local-origins-changed" notifyPayload
        (s', s')
      persistOriginsSnapshot stUpd
      let afterRow? := stUpd.localOrigins.find? (fun r => r.id == missionId)
      if let some ar := afterRow? then
        if ar.localSyncPending && ar.ackedSeq < ar.syncSeq then
          shouldRetryNext := true
    else if unsupportedRoute then
      let stUnsup ← stRef.modifyGet fun s =>
        let nextUnsup := if normEp.isEmpty || s.unsupportedOriginSyncEndpoints.contains normEp then s.unsupportedOriginSyncEndpoints else s.unsupportedOriginSyncEndpoints.push normEp
        let nextRows := s.localOrigins.map fun r =>
          if r.id == missionId || (!normEp.isEmpty && r.endpoint == normEp && r.localSyncPending) then
            { r with syncLocalOnly := true, syncError := none }
          else r
        let s' := ({ s with localOrigins := nextRows, unsupportedOriginSyncEndpoints := nextUnsup }).enqueueNamedEvent "orb-local-origins-changed" notifyPayload
        (s', s')
      persistOriginsSnapshot stUnsup
    else if rejected409 then
      let stRej ← stRef.modifyGet fun s =>
        let nextRows := s.localOrigins.map fun r =>
          if r.id == missionId then
            { r with
              localSyncPending := false
              syncError := lastErr?
              lastConflictCode := some "conflict_409"
              retryableConflict := false }
          else r
        let s' := ({ s with localOrigins := nextRows }).enqueueNamedEvent "orb-local-origins-changed" notifyPayload
        (s', s')
      persistOriginsSnapshot stRej
    else if let some em := lastErr? then
      let stErr ← stRef.modifyGet fun s =>
        let nextRows := s.localOrigins.map fun r =>
          if r.id == missionId then { r with syncError := some em } else r
        let s' := ({ s with localOrigins := nextRows }).enqueueNamedEvent "orb-local-origins-changed" notifyPayload
        (s', s')
      persistOriginsSnapshot stErr
  finally
    stRef.modify fun s => { s with syncingOriginIds := s.syncingOriginIds.filter (· != missionId) }
    notifySseWakeups
  if shouldRetryNext then
    syncLocalOriginToCore stRef missionId apiUrl tok remainingPasses

/-- VPN-exit-allocating Core grant endpoints (`/antigravity-grant`, `/google-ai-plan-grant`)
    may cold-start and dual-stack-verify an AirVPN WireGuard tunnel after a Core deploy
    (`AirVpnTunnel.startVerified`, 15–35 s). Give them a 60 s stream deadline instead of 15 s. -/
def corePostTimeoutMs (subPath : String) : UInt32 :=
  if subPath.endsWith "/antigravity-grant" || subPath.endsWith "/google-ai-plan-grant" then
    60000
  else
    15000

/-- A stream deadline expiry on a long-timeout grant POST means TCP/TLS/HTTP2 reached Core and Core
    is still inside `AccountVpnPool.allocate`. Retrying alternate hostnames for the same Core would
    only queue duplicate tunnel allocations behind the first one. -/
def shouldRetryNextCoreOrigin (timeoutMs : UInt32) (err : String) : Bool :=
  !(timeoutMs ≥ 45000 && err.contains "stream deadline exceeded")

private def postCoreJson
    (st : LocaldState)
    (apiUrl : String)
    (tok : String)
    (subPath : String)
    (payload : JVal)
    (extraHdrs : Array (String × String) := #[])
    : IO (Except String (Nat × ByteArray)) := do
  let reqBody := (renderCompact payload).toUTF8
  let tok ← freshSessionToken apiUrl tok
  if let some ov ← coreHttpTestOverrideRef.get then
    return ← ov "POST" apiUrl subPath (.obj #[
      ("token", .str tok),
      ("payload", payload)
    ])
  let reqHdrs : Array (String × String) := #[
    ("Authorization", s!"Bearer {tok}"),
    ("Content-Type", "application/json")
  ] ++ extraHdrs
  let timeoutMs := corePostTimeoutMs subPath
  let origins := candidateOriginsFor apiUrl
  let mut lastNetErr := "no candidate HTTPS origin"
  for orig in origins do
    if let some (true, host, port, pfx) := parseOriginHostPort orig then
      let relPath := pfx ++ subPath
      let res ←
        match st.h2Pool? with
        | some pool =>
          match ← pool.request 1 "POST" host port relPath reqHdrs reqBody (2 * 1024 * 1024) true 8000 timeoutMs with
          | .ok pooled => pure (.ok pooled.response)
          | .error e => pure (.error e)
        | none =>
          OrbNetLeaf.TlsHttp.httpsRequest "POST" host port relPath reqHdrs reqBody (2 * 1024 * 1024) true timeoutMs
      match res with
      | .ok up => return .ok (up.status, up.body)
      | .error e =>
        lastNetErr := e
        if !shouldRetryNextCoreOrigin timeoutMs e then break
  return .error s!"error sending request ({subPath}): {lastNetErr}"

private def getCoreJson
    (st : LocaldState)
    (apiUrl : String)
    (tok : String)
    (subPath : String)
    : IO (Except String (Nat × ByteArray)) := do
  let tok ← freshSessionToken apiUrl tok
  if let some ov ← coreHttpTestOverrideRef.get then
    return ← ov "GET" apiUrl subPath (.obj #[("token", .str tok)])
  let reqHdrs : Array (String × String) := #[
    ("Authorization", s!"Bearer {tok}"),
    ("Accept", "application/json")
  ]
  let origins := candidateOriginsFor apiUrl
  let mut lastNetErr := "no candidate HTTPS origin"
  for orig in origins do
    if let some (true, host, port, pfx) := parseOriginHostPort orig then
      let relPath := pfx ++ subPath
      let res ←
        match st.h2Pool? with
        | some pool =>
          match ← pool.request 1 "GET" host port relPath reqHdrs ByteArray.empty (2 * 1024 * 1024) true 8000 15000 with
          | .ok pooled => pure (.ok pooled.response)
          | .error e => pure (.error e)
        | none =>
          OrbNetLeaf.TlsHttp.httpsRequest "GET" host port relPath reqHdrs ByteArray.empty (2 * 1024 * 1024) true 15000
      match res with
      | .ok up => return .ok (up.status, up.body)
      | .error e => lastNetErr := e
  return .error s!"error sending request ({subPath}): {lastNetErr}"

private def defaultBinaryForLocalHarness (harness : String) : String :=
  match harness.trimAscii.toString.toLower with
  | "claudecode" | "claude" => "claude"
  | "codex" => "codex"
  | "pi" => "pi"
  | "opencode" => "opencode"
  | "antigravity" | "agy" => "agy"
  | "grok" => "grok"
  | "vibe" => "vibe-acp"
  | other => other

private def terminalStatusForLocalRun (rs : OrbBin.ClaudeControl.LocalRunState) : String :=
  terminalStatusForRunSummary (toLocalRunSummary rs)

/-! ## Local missions on Core accounts

A mission placed on this computer can run Claude Code, Codex or OpenCode on the provider
accounts Orb Core holds instead of this computer's own logins. Each turn asks Core for a
fresh 24-hour mission proxy token (`POST /api/control/missions/:id/proxy-token`, with the
user's Core session) and launches the harness with the same environment and arguments Core
gives its own turns (`OrbBin.HarnessProxy`), pointed at Core's public `/v1`. The token lives
only in the harness's environment: it is never logged, persisted or put on a command line.

Antigravity has no base-URL setting and checks its account with Google itself, so a turn runs
as on a fleet node: it asks Core for an account (`POST /api/control/missions/:id/antigravity-grant`),
Core chooses one then (an exhausted or parked account is replaced on the next turn) and lends its
login and its VPN exit. The login is written only into the mission's private home and removed
when the turn ends; every request leaves through the account's exit via Core's account relay
(`OrbBin.HarnessProxy.antigravityTurnEnv`). -/

/-- `"core"` or `"local"` (the default) from a request field or a stored binding. -/
def parseAccountSource (raw : String) : String :=
  if raw.trimAscii.toString.toLower == "core" then "core" else "local"

/-- Core's public origin for the model router: the connection's HTTPS API URL without a
    trailing slash. A token is never sent to Core over plain HTTP. -/
def coreRouterBase? (apiUrl : String) : Option String :=
  let t := (apiUrl.trimAscii.toString.dropEndWhile (· == '/')).toString
  if t.startsWith "https://" && t.length > "https://".length then some t else none

/-- POST a JSON body to a Core path with the user's session; injected so tests can fake Core. -/
abbrev CorePost := String → JVal → IO (Except String (Nat × ByteArray))

/-- Ask Core for a mission proxy token. Error text never contains the token: a successful
    response body is only read for its fields, and only refusals are quoted. -/
def mintCoreProxyToken (post : CorePost) (missionId harness model : String) :
    IO (Except String (String × OrbBin.HarnessProxy.ModelPolicies)) := do
  match ← post s!"/api/control/missions/{missionId}/proxy-token" (.obj #[("harness", .str harness), ("model", .str model)]) with
  | .error e => return .error s!"Core accounts: could not reach Core for a model token ({e})."
  | .ok (status, body) =>
    if !(200 ≤ status && status < 300) then
      let det := ((String.fromUTF8? body).getD "").trimAscii.toString.take 240 |>.toString
      if status == 404 then
        return .error "Core accounts: this mission is not on Core, so Core cannot lend it a model account. Choose a project, or use Local login."
      return .error s!"Core accounts: Core refused a model token ({status}): {det}"
    let some jv := (parseBytes body).toOption
      | return .error "Core accounts: Core sent an unreadable model token response."
    let some tok := (jv.fieldStr? "token").map (·.trimAscii.toString) |>.filter (·.startsWith "orb-mpt-v1_")
      | return .error "Core accounts: Core sent no model token."
    return .ok (tok, OrbBin.HarnessProxy.readModelPolicies (jv.fieldOrNull "model_policies"))

/-- Core's answer for one Antigravity turn: the account, its login and its VPN exit. -/
structure CoreAntigravityAccount where
  accountId : String
  label : String
  accessToken : String
  refreshToken : String
  expiresAtMs : Nat
  proxyEnv : Array (String × String)
  mcpToken : String := ""

/-- Ask Core for this turn's Antigravity account. Error text never contains the login: a
    successful answer is only read for its fields, and only refusals are quoted. Without a proxy
    for the account's VPN exit the turn does not start (fail closed). -/
def fetchCoreAntigravityAccount (post : CorePost) (missionId model : String) (clientBuild : String := "") :
    IO (Except String CoreAntigravityAccount) := do
  -- The client revision and the desktop's build let Core refuse an outdated desktop plainly
  -- (`local_client_outdated`) instead of letting it fail later in ways that look like Google's.
  let body := JVal.obj #[("model", .str model),
    ("relay_protocol", .nat OrbBin.HarnessProxy.antigravityRelayProtocol), ("client_build", .str clientBuild)]
  match ← post s!"/api/control/missions/{missionId}/antigravity-grant" body with
  | .error e => return .error s!"Core accounts: could not reach Core for an Antigravity account ({e})."
  | .ok (status, body) =>
    if !(200 ≤ status && status < 300) then
      if status == 404 then
        return .error "Core accounts: this mission is not on Core, so Core cannot lend it an Antigravity account. Choose a project, or use Local login."
      let jv? := (parseBytes body).toOption
      let msg := (jv?.bind (·.fieldStr? "message")).getD
        (((String.fromUTF8? body).getD "").trimAscii.toString.take 240).toString
      -- Shown as Core wrote it: the user's next step is on this computer.
      if jv?.bind (·.fieldStr? "error") == some "local_client_outdated" then return .error msg
      return .error s!"Core accounts: {msg}"
    let some jv := (parseBytes body).toOption
      | return .error "Core accounts: Core sent an unreadable Antigravity account."
    let login := jv.fieldOrNull "login"
    let access := ((login.fieldStr? "access_token").getD "").trimAscii.toString
    let refresh := ((login.fieldStr? "refresh_token").getD "").trimAscii.toString
    let proxyEnv : Array (String × String) := match jv.field? "proxy_env" with
      | some (.obj kvs) => kvs.filterMap fun (k, v) => v.asStr?.map (k, ·)
      | _ => #[]
    if access.isEmpty then
      return .error "Core accounts: Core sent no Antigravity login."
    unless proxyEnv.any (fun (k, v) => k == "HTTPS_PROXY" && !v.isEmpty) do
      return .error "Core accounts: Core sent no VPN route for the Antigravity account, so the turn does not start."
    return .ok { accountId := ((jv.fieldStr? "account_id").getD "").trimAscii.toString
                 label := ((jv.fieldStr? "account_label").getD "").trimAscii.toString
                 accessToken := access, refreshToken := refresh
                 expiresAtMs := (login.fieldNat? "expires_at").getD 0, proxyEnv
                 mcpToken := ((jv.fieldStr? "mcp_token").getD "").trimAscii.toString }

/-- The login file of a mission's private Antigravity home. -/
def antigravityLoginFile (home : String) : System.FilePath :=
  System.FilePath.mk home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"

/-- Remove the lent login from a mission's home (after its turn, or left over by a crash). -/
def removeAntigravityLogin (home : String) : IO Unit := do
  discard <| (IO.FS.removeFile (antigravityLoginFile home)).toBaseIO

/-- Remove every lent login under `stateRoot`'s Antigravity homes: at start no turn runs, so any
    login there was left by a turn that did not end cleanly. -/
def sweepAntigravityLogins (stateRoot : String) : IO Unit := do
  let dir := System.FilePath.mk stateRoot / "agy-home"
  let .ok entries ← (dir.readDir).toBaseIO | return
  for e in entries do removeAntigravityLogin e.path.toString

/-- Symlink the user's local developer configs and Antigravity MCP/skills into the private
    Antigravity home so `agy` keeps `sandboxed` MCP (`consult_model`), `git`, `ssh`, `gh`,
    and local toolchains while its Google OAuth login stays isolated in `.gemini/antigravity-cli`. -/
def hydrateAntigravityPrivateHome (realHome privateHome : String) : IO Unit := do
  let srcRoot := realHome.trimAscii.toString
  if srcRoot.isEmpty || srcRoot == privateHome then return
  let linkIfExists (src dst : String) : IO Unit := do
    if ← System.FilePath.pathExists src then
      discard <| (IO.Process.output { cmd := "ln", args := #["-sfn", src, dst] }).toBaseIO
  -- Antigravity skills & rules (never link `.gemini/antigravity-cli` or `mcp_config.json`, which
  -- must hold a mission-scoped MCP session instead of the user's missionless external token).
  let privMcpPath := s!"{privateHome}/.gemini/config/mcp_config.json"
  let privMcpSt ← OrbBin.PosixExt.statPath privMcpPath
  if privMcpSt.isSymlink then
    discard <| (IO.FS.removeFile privMcpPath).toBaseIO
  linkIfExists s!"{srcRoot}/.gemini/config/skills" s!"{privateHome}/.gemini/config/skills"
  linkIfExists s!"{srcRoot}/.gemini/config/rules" s!"{privateHome}/.gemini/config/rules"
  -- Git, SSH, GitHub CLI config, and local toolchains.
  linkIfExists s!"{srcRoot}/.gitconfig" s!"{privateHome}/.gitconfig"
  linkIfExists s!"{srcRoot}/.ssh" s!"{privateHome}/.ssh"
  linkIfExists s!"{srcRoot}/.config/git" s!"{privateHome}/.config/git"
  linkIfExists s!"{srcRoot}/.config/gh" s!"{privateHome}/.config/gh"
  linkIfExists s!"{srcRoot}/.elan" s!"{privateHome}/.elan"
  linkIfExists s!"{srcRoot}/.cargo" s!"{privateHome}/.cargo"
  linkIfExists s!"{srcRoot}/.rustup" s!"{privateHome}/.rustup"
  linkIfExists s!"{srcRoot}/.local" s!"{privateHome}/.local"
  linkIfExists s!"{srcRoot}/.nix-profile" s!"{privateHome}/.nix-profile"
  linkIfExists s!"{srcRoot}/.orb" s!"{privateHome}/.orb"

/-- Best-effort GitHub CLI token from the host desktop session (which has the real D-Bus keyring),
    forwarded as `GH_TOKEN` so `gh` works inside a private Antigravity home where `DBUS_SESSION_BUS_ADDRESS`
    is intentionally isolated. Never logs the token. -/
private def resolveHostGhToken? : IO (Option String) := do
  let fromEnv := ((← IO.getEnv "GH_TOKEN").getD "").trimAscii.toString
  if !fromEnv.isEmpty && !fromEnv.contains '\n' then return some fromEnv
  match ← (IO.Process.output { cmd := "gh", args := #["auth", "token"] }).toBaseIO with
  | .ok out =>
    if out.exitCode == 0 then
      let tok := out.stdout.trimAscii.toString
      if !tok.isEmpty && !tok.contains '\n' then return some tok
    return none
  | .error _ => return none

/-- Write a private `0600` `.gemini/config/mcp_config.json` inside `privateHome` so `agy` calls
    Core's `sandboxed` MCP with a mission-scoped executor token (`read_mission_board` and
    `write_mission_board` know their own `missionId`), while preserving any other MCP servers
    configured in `realHome` and never mutating `realHome`. -/
def writeAntigravityPrivateMcpConfig
    (realHome privateHome apiBase missionId mcpToken : String) : IO Unit := do
  let srcRoot := realHome.trimAscii.toString
  let privMcpPath := System.FilePath.mk s!"{privateHome}/.gemini/config/mcp_config.json"
  let privSt ← OrbBin.PosixExt.statPath privMcpPath.toString
  if privSt.isSymlink then
    discard <| (IO.FS.removeFile privMcpPath).toBaseIO
  let mut otherServers : Array (String × JVal) := #[]
  let mut existingSandboxed? : Option JVal := none
  if !srcRoot.isEmpty && srcRoot != privateHome then
    let srcMcp := System.FilePath.mk s!"{srcRoot}/.gemini/config/mcp_config.json"
    if ← srcMcp.pathExists then
      if let .ok raw ← (IO.FS.readFile srcMcp).toBaseIO then
        if let .ok parsed := OrbBin.Json.parse raw then
          if let some (.obj srvs) := parsed.field? "mcpServers" then
            for (k, v) in srvs do
              if k == "sandboxed" then existingSandboxed? := some v
              else otherServers := otherServers.push (k, v)
  let existingCmd? : Option String ← do
    match existingSandboxed?.bind (·.fieldStr? "command") with
    | some cmd =>
      let clean := cmd.trimAscii.toString
      if !clean.isEmpty && (← System.FilePath.pathExists clean) then pure (some clean)
      else pure none
    | none => pure none
  let cleanTok := mcpToken.trimAscii.toString
  let cleanBase := OrbBin.PosixExt.stripTrailingSlash apiBase.trimAscii.toString
  let sandboxedEntry? : Option JVal :=
    if !cleanTok.isEmpty && !cleanBase.isEmpty then
      match existingCmd? with
      | some bin =>
        some (.obj #[
          ("command", .str bin),
          ("args", .arr #[]),
          ("env", .obj #[
            ("SANDBOXED_MCP_API_URL", .str cleanBase),
            ("SANDBOXED_MCP_TOKEN", .str cleanTok),
            ("SANDBOXED_SH_MISSION_ID", .str missionId)
          ]),
          ("disabled", .bool false)
        ])
      | none =>
        some (.obj #[
          ("serverUrl", .str s!"{cleanBase}/api/mcp/rpc"),
          ("headers", .obj #[("Authorization", .str s!"Bearer {cleanTok}")]),
          ("disabled", .bool false)
        ])
    else
      match existingSandboxed? with
      | some sb =>
        let baseEnvPairs : Array (String × JVal) :=
          match sb.field? "env" with
          | some (.obj kvs) => kvs.filter (fun (k, _) => k != "SANDBOXED_SH_MISSION_ID")
          | _ => #[]
        let nextEnv := JVal.obj (baseEnvPairs.push ("SANDBOXED_SH_MISSION_ID", .str missionId))
        some (sb.setField "env" nextEnv)
      | none => none
  let finalServers :=
    match sandboxedEntry? with
    | some sb => otherServers.push ("sandboxed", sb)
    | none => otherServers
  if !finalServers.isEmpty then
    let outDoc := renderCompact (.obj #[("mcpServers", .obj finalServers)]) ++ "\n"
    discard <| OrbBin.PosixExt.writeAtomicPrivate0600 privMcpPath outDoc.toUTF8

/-- One Antigravity turn on Core accounts, as on a fleet node: the account's login in the
    mission's private home under `stateRoot` (`agy-home/<mission>`, `0700`, never the user's own
    `agy` or keyring), and every request through the account's VPN exit. Linux only: elsewhere the
    CLI's keyring is not the D-Bus one this isolates. -/
def coreAntigravitySetup (post : CorePost) (model base stateRoot missionId agyBin : String) (clientBuild : String := "") :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  if System.Platform.isOSX || System.Platform.isWindows then
    return .error "Core accounts for Antigravity run only on Linux for now; use Local login."
  unless !missionId.isEmpty && missionId.length ≤ 128 && missionId.all (fun c => c.isAlphanum || c == '-' || c == '_') do
    return .error "Core accounts: invalid mission id."
  let agy? ← if !agyBin.trimAscii.toString.isEmpty && (← System.FilePath.pathExists agyBin.trimAscii.toString) then
      pure (some agyBin.trimAscii.toString)
    else OrbBin.ClaudeControl.resolveHarnessBinary? "agy"
  let some agy := agy? | return .error "CLI binary for antigravity is not installed"
  let home := s!"{stateRoot}/agy-home/{missionId}"
  for dir in [home, s!"{home}/.gemini", s!"{home}/.gemini/antigravity-cli", s!"{home}/.gemini/config", s!"{home}/.orb-runtime", s!"{home}/.config"] do
    if let .error e ← OrbBin.PosixExt.ensurePrivateDir0700 dir then
      return .error s!"Core accounts: could not prepare the private Antigravity home ({e})."
  let realHome := ((← IO.getEnv "HOME").getD "").trimAscii.toString
  hydrateAntigravityPrivateHome realHome home
  let hooksFile := System.FilePath.mk home / ".gemini" / "config" / "hooks.json"
  if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 hooksFile
      OrbBin.ClaudeControl.antigravityNoScheduleHooksJson.toUTF8 then
    return .error "Core accounts: could not write Orb's Antigravity hooks into the mission's private home."
  match ← fetchCoreAntigravityAccount post missionId model clientBuild with
  | .error e => return .error e
  | .ok acct =>
    writeAntigravityPrivateMcpConfig realHome home base missionId acct.mcpToken
    let doc := OrbBin.HarnessProxy.antigravityLoginDocument acct.accessToken acct.refreshToken
      (formatUtcIso8601 (acct.expiresAtMs / 1000).toUInt64)
    if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 (antigravityLoginFile home) doc.toUTF8 then
      return .error "Core accounts: could not write the Antigravity login into the mission's private home."
    let baseEnv := OrbBin.HarnessProxy.antigravityTurnEnv home acct.proxyEnv
    let env := match ← resolveHostGhToken? with
      | some ghTok => baseEnv.push ("GH_TOKEN", ghTok)
      | none => baseEnv
    return .ok { env
                 model := if model.isEmpty then none else some model
                 bin? := some agy
                 account? := if acct.label.isEmpty then none else some acct.label
                 accountId? := if acct.accountId.isEmpty then none else some acct.accountId
                 loginHome? := some home }

/-- One Google AI Ultra plan turn of `harness` on Core accounts, as on a fleet node: Core lends an
    account's sign-in for the turn (`/google-ai-plan-grant`), which lives in the mission's private
    directory under `stateRoot` (`plan-home/<harness>/<mission>`, `0700`): Pi's agent directory with an
    `auth.json` holding only it, or OpenCode's own data directories with it imported (OpenCode >=
    2.5.1, run `--standalone`). Requests go from the harness straight to Google through the
    account's VPN exit. `finishCorePlanTurn` gives the refreshed sign-in back. -/
def corePlanSetup (post : CorePost) (harness model stateRoot missionId harnessBin : String) :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  unless !missionId.isEmpty && missionId.length ≤ 128 && missionId.all (fun c => c.isAlphanum || c == '-' || c == '_') do
    return .error "Core accounts: invalid mission id."
  let bin? ← OrbBin.ClaudeControl.resolveHarnessBinary? harness
    (if harnessBin.trimAscii.toString.isEmpty then none else some harnessBin.trimAscii.toString)
  let some bin := bin? | return .error s!"CLI binary for {harness} is not installed"
  let (status, body) ← match ← post s!"/api/control/missions/{missionId}/google-ai-plan-grant"
      (.obj #[("harness", .str harness), ("model", .str model)]) with
    | .error e => return .error s!"Core accounts: could not reach Core for a Google AI Ultra plan sign-in ({e})."
    | .ok r => pure r
  let jv? := (parseBytes body).toOption
  if !(200 ≤ status && status < 300) then
    let msg := (jv?.bind (·.fieldStr? "message")).getD "Core could not provide a Google AI Ultra plan sign-in."
    return .error s!"Core accounts: {msg}"
  let some grant := jv? | return .error "Core accounts: Core sent an unreadable plan sign-in."
  unless OrbBin.GoogleAiPlan.matchesLocalGrant missionId harness model grant do
    return .error "Core accounts: the plan grant does not match this mission, harness and model. Refresh the mission."
  let some lease := grant.fieldStr? "lease" | return .error "Core accounts: Core sent no plan lease."
  let decoded := (grant.fieldStr? "login_b64").bind fun b => OrbBin.PosixExt.base64Decode? b.trimAscii.toString
  let some file := decoded.bind String.fromUTF8?
    | return .error "Core accounts: Core sent no plan sign-in."
  let proxyEnv : Array (String × String) := match grant.field? "proxy_env" with
    | some (.obj kvs) => kvs.filterMap fun (k, v) => v.asStr?.map (k, ·)
    | _ => #[]
  let home := s!"{stateRoot}/plan-home/{harness}/{missionId}"
  let giveBack : String → IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := fun msg => do
    discard <| post "/api/google-ai-plan/turn-login" (.obj #[("lease", .str lease), ("finished", .bool true), ("error", .str msg)])
    return .error msg
  if harness == "opencode" then
    try IO.FS.removeDirAll home catch _ => pure ()
  for d in [home, s!"{home}/data", s!"{home}/config", s!"{home}/state", s!"{stateRoot}/plan-home/opencode-cache"] do
    if let .error _ ← OrbBin.PosixExt.ensurePrivateDir0700 d then
      return ← giveBack "Core accounts: could not prepare the plan sign-in's private directory."
  let base := { model := some model, account? := grant.fieldStr? "account_label", accountId? := grant.fieldStr? "account_id"
                planLease? := some lease, planHome? := some home : OrbBin.HarnessProxy.HarnessProxySetup }
  if harness == "pi" then
    if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 (System.FilePath.mk home / "auth.json") file.toUTF8 then
      return ← giveBack "Core accounts: could not write the plan sign-in."
    return .ok { base with env := #[("PI_CODING_AGENT_DIR", home)] ++ proxyEnv }
  let env := OrbBin.GoogleAiPlan.openCodeEnv home s!"{stateRoot}/plan-home/opencode-cache"
  let loginPath := System.FilePath.mk home / "login.json"
  if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 loginPath file.toUTF8 then
    return ← giveBack "Core accounts: could not write the plan sign-in."
  let out? ← try some <$> IO.Process.output {
      cmd := bin
      args := #["auth", "import", loginPath.toString, "--standalone"]
      env := env.map fun (k, v) => (k, some v) } catch _ => pure none
  try IO.FS.removeFile loginPath catch _ => pure ()
  unless out?.any (·.exitCode == 0) do
    try IO.FS.removeDirAll home catch _ => pure ()
    return ← giveBack "Core accounts: this computer's OpenCode could not import the Google AI Ultra plan sign-in (OpenCode 2.5.1 or newer is needed)."
  return .ok { base with env := env ++ proxyEnv, bin? := some bin }

/-- After a Google AI Ultra plan turn on Core accounts: give Core the sign-in the harness
    refreshed and the turn's outcome (`PUT /api/google-ai-plan/turn-login`, which ends the lease),
    then remove the sign-in from this computer. -/
def finishCorePlanTurn (post : CorePost) (harness : String) (setup : OrbBin.HarnessProxy.HarnessProxySetup)
    (err? : Option String) : IO Bool := do
  let some lease := setup.planLease? | return false
  let some home := setup.planHome? | return false
  let raw? ← if harness == "pi" then
      try some <$> IO.FS.readFile (System.FilePath.mk home / "auth.json") catch _ => pure none
    else match setup.bin? with
      | none => pure none
      | some bin => do
        let out? ← try some <$> IO.Process.output {
            cmd := bin
            args := #["auth", "export", "google-ai-plan", "--standalone"]
            env := setup.env.map fun (k, v) => (k, some v) } catch _ => pure none
        pure ((out?.filter (·.exitCode == 0)).map (·.stdout))
  let mut body : Array (String × JVal) := #[("lease", .str lease), ("finished", .bool true),
    ("error", match err? with | some e => .str e | none => .null)]
  if let some raw := raw? then body := body.push ("login_b64", .str (OrbBin.PosixExt.base64Encode raw.toUTF8))
  let response ← post "/api/google-ai-plan/turn-login" (.obj body)
  if harness == "pi" then
    try IO.FS.removeFile (System.FilePath.mk home / "auth.json") catch _ => pure ()
  else
    try IO.FS.removeDirAll home catch _ => pure ()
  return match response with
    | .ok (status, _) => 200 ≤ status && status < 300
    | .error _ => false

/-- Environment, arguments and model for one turn of `harness` on Core accounts. -/
def coreAccountsSetup (post : CorePost) (harness model apiUrl stateRoot missionId : String)
    (harnessBin : String := "") (clientBuild : String := "") :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  -- `Orb.LaunchAdmission.clientCoreAccountsAvailable`: the router harnesses, and Antigravity on a grant.
  unless Orb.LaunchAdmission.clientCoreAccountsAvailable harness do
    return .error s!"Core accounts are not available for {harness} on this computer; use Local login."
  let some base := coreRouterBase? apiUrl
    | return .error "Core accounts need an HTTPS connection to Orb Core."
  if harness == "antigravity" then
    return ← coreAntigravitySetup post model base stateRoot missionId harnessBin clientBuild
  -- A Google AI Ultra plan model runs on a sign-in Core lends, never through its router.
  if OrbBin.GoogleAiPlan.isPlanModel model then
    return ← corePlanSetup post harness model stateRoot missionId harnessBin
  match ← mintCoreProxyToken post missionId harness model with
  | .error e => return .error e
  | .ok (tok, policies) =>
    let catalog := policies.map fun (key, _) => (key, key)
    match ← OrbBin.HarnessProxy.harnessProxySetupWithHome harness model base tok stateRoot missionId catalog policies with
    | .error e => return .error s!"Core accounts: {e}"
    | .ok setup => return .ok setup

private def settleCoreClientRunReceipt
    (st : LocaldState)
    (missionId : String)
    (apiUrl : String)
    (tok : String)
    (runId : String)
    (gen : UInt64)
    (status : String := "interrupted")
    (assistantText : String := "")
    (activities : Array OrbBin.ClaudeControl.LocalActivityItem := #[])
    (cancelled : Bool := false)
    (errorMessage? : Option String := none) : IO (Except String Unit) := do
  if OrbBin.PosixExt.parseUuidCanonical? runId != some runId || gen == 0 || gen > 0x7fffffffffffffff then
    return .error "Invalid local settlement receipt"
  let trimmedText := assistantText.trimAscii.toString
  let persistableActs := activities.filter fun act =>
    act.kind != "status" && act.id != "antigravity:status" &&
      (act.kind != "thinking" || !(act.detail?.getD "").trimAscii.toString.isEmpty)
  if !trimmedText.isEmpty || !persistableActs.isEmpty then
    let mut txFields : Array (String × JVal) := #[
      ("id", .str runId),
      ("role", .str "assistant"),
      ("content", .str assistantText),
      ("generation", JVal.uint64 gen)
    ]
    txFields := txFields.push ("run_id", .str runId)
    if !persistableActs.isEmpty then
      txFields := txFields.push ("activities", .arr (persistableActs.map OrbBin.ClaudeControl.LocalActivityItem.toJVal))
    let txPayload : JVal := .obj txFields
    let txHdr := #[("Idempotency-Key", s!"tx:{missionId}:{runId}")]
    match ← postCoreJson st apiUrl tok s!"/api/control/missions/{missionId}/client-transcript" txPayload txHdr with
    | .error e => return .error e
    | .ok (txStatus, txBody) =>
      if !(200 ≤ txStatus && txStatus < 300) then
        let det := ((String.fromUTF8? txBody).getD "").trimAscii.toString.take 240 |>.toString
        if !(trimmedText.isEmpty && txStatus == 400 && (det.splitOn "Valid role and non-empty content required").length > 1) then
          return .error s!"Could not deliver finished local transcript ({txStatus}): {det}"
  let settleFields : Array (String × JVal) := #[
    ("run_id", .str runId),
    ("status", .str status),
    ("generation", JVal.uint64 gen)
  ]
  -- An interrupted launch or dead process alone does not establish a user stop.
  let stopped := cancelled && status == "interrupted"
  let failureDiag? : Option String :=
    if status != "failed" then none
    else
      match errorMessage?.map (·.trimAscii.toString) |>.filter (!·.isEmpty) with
      | some msg => some (msg.take 500).toString
      | none =>
        match activities.reverse.find? (fun a => !a.done && a.kind != "status") with
        | some hung => some (s!"Harness exited while tool '{hung.label}' was still running".take 500).toString
        | none => none
  let mut payloadFields := if stopped then
    settleFields.push ("cancelled", .bool true) else settleFields
  if let some diag := failureDiag? then
    payloadFields := payloadFields.push ("error", .str diag)
  let settlePayload : JVal := .obj payloadFields
  -- A desktop interruption may have arrived without the stop evidence.
  let suffix := if stopped then ":cancelled" else ""
  let idemHdr := #[("Idempotency-Key", s!"cstatus:{missionId}:{runId}:{status}{suffix}")]
  match ← postCoreJson st apiUrl tok s!"/api/control/missions/{missionId}/client-status" settlePayload idemHdr with
  | .error e => return .error e
  | .ok (setStatus, setBody) =>
    if 200 ≤ setStatus && setStatus < 300 then
      return .ok ()
    let det := ((String.fromUTF8? setBody).getD "").trimAscii.toString.take 240 |>.toString
    return .error s!"Could not reconcile previous run ({setStatus}): {det}"

/-- Install the settle hook `reattachedSettleHookRef` points to. orb-locald calls it at startup
    (`OrbLocald.CliMain.main`, and the self-test) before it serves anything. Until 10 Dec 2026 an
    `initialize` installed it at import, which made turbo-lean refuse to cache this module. -/
def installReattachedSettleHook : IO Unit := do
  reattachedSettleHookInstalled.set true
  reattachedSettleHookRef.set fun stRef targetMissionId finalRs termStatus => do
    let stFin ← stRef.get
    let (sessEp, sessTok) ← latestSessionRef.get
    let saved := canonicalDesktopConnection stFin.connectionJson
    let ep := (if !sessEp.isEmpty then sessEp else (saved.fieldStr? "api_url").map normalizeEndpointKey |>.getD "").trimAscii.toString
    let tok := (if !sessTok.isEmpty then sessTok else (saved.fieldStr? "token").getD "").trimAscii.toString
    if tok.isEmpty || !ep.startsWith "https://" then return
    let needsCoreSync :=
      stFin.localOrigins.any (fun r => r.id == targetMissionId && r.localSyncPending && r.ackedSeq < r.syncSeq)
    if needsCoreSync then
      syncLocalOriginToCore stRef targetMissionId ep tok 2
    else
      -- A receiptless legacy manifest may describe an entirely different
      -- process. Inspecting the current run cannot recover its identity.
      if let some runId := finalRs.receiptRunId? then
        let stNow ← stRef.get
        discard <| settleCoreClientRunReceipt stNow targetMissionId ep tok runId finalRs.generation termStatus finalRs.text finalRs.activities finalRs.stopping

/-- Inspect and settle any orphaned Core `client-run` receipt on this machine.
    Returns `.ok (some true)` when a receipt was settled, `.ok (some false)` when Core confirmed
    no matching completed run on this machine, or `.ok none` when Core/mission does not use `client-run`. -/
private def reconcileCoreClientRunIfSupported
    (stRef : IO.Ref LocaldState)
    (missionId : String)
    (apiUrlRaw : String)
    (tokenRaw : String)
    : IO (Except String (Option Bool)) := do
  let tok := tokenRaw.trimAscii.toString
  let apiUrl := apiUrlRaw.trimAscii.toString
  if tok.isEmpty || missionId.isEmpty || !apiUrl.startsWith "https://" then
    return .ok none
  let st0 ← stRef.get
  let isUnsyncedLocal := st0.localOrigins.any fun r =>
    r.id == missionId && (r.localSyncPending || r.syncLocalOnly)
  if isUnsyncedLocal then
    return .ok none
  let clientUuid ← ensureMachineId stRef
  let st ← stRef.get
  let runSubPath := s!"/api/control/missions/{missionId}/client-run"
  let inspectPayload : JVal := .obj #[("op", .str "inspect"), ("client_id", .str clientUuid)]
  match ← postCoreJson st apiUrl tok runSubPath inspectPayload with
  | .error e => return .error e
  | .ok (inspStatus, inspBody) =>
    if inspStatus == 404 || inspStatus == 405 || inspStatus == 501 then
      -- A missing or inaccessible mission is not an unsupported protocol.
      let base := s!"/api/control/missions/{missionId}"
      match ← getCoreJson st apiUrl tok (base ++ "?include_history=false") with
      | .error e => return .error e
      | .ok (code, body) =>
        if !(200 ≤ code && code < 300) then return .error s!"Mission unavailable ({code})"
        let .ok detail := parseBytes body | return .error "Invalid mission detail"
        if detail.fieldStr? "id" != some missionId then return .error "Mismatched mission detail"
      match ← getCoreJson st apiUrl tok (base ++ "/machine-transfer") with
      | .error e => return .error e
      | .ok (code, _) =>
        if code == 404 || code == 405 || code == 501 then return .ok none
        return .error "Core client-run permit unavailable"
    if 200 ≤ inspStatus && inspStatus < 300 then
      match parseBytes inspBody with
      | .error e => return .error s!"Invalid previous run receipt JSON: {e}"
      | .ok inspJv =>
        let some (prevRunId, prevGen) := OrbBin.ClaudeControl.clientRunPair? inspJv
          | return .error "Invalid previous run receipt"
        let mgr ← ensureWarmManager stRef
        let some rs ← OrbBin.ClaudeControl.getRunState? mgr missionId
          | return .ok (some false)
        if !rs.done then return .error "This mission is still running locally or waiting for your answer."
        if rs.receiptRunId? != some prevRunId || rs.generation != prevGen then
          return .ok (some false)
        let settleStatus := terminalStatusForLocalRun rs
        let settleText := rs.text
        let settleActs := rs.activities
        match ← settleCoreClientRunReceipt st missionId apiUrl tok prevRunId prevGen settleStatus settleText settleActs rs.stopping with
        | .error e => return .error e
        | .ok () =>
          let (stSettled, originsChanged) ← stRef.modifyGet fun s =>
            let (nextOrigins, changed) := s.localOrigins.foldl (fun (acc, anyChanged) r =>
              if r.id == missionId then
                let (nextStatus, nextLocalRunActive, rowChanged) :=
                  applyCoreSettleToOrigin r.status r.localRunActive settleStatus
                let nextRow :=
                  if rowChanged then
                    { r with localRunActive := nextLocalRunActive, status := nextStatus }
                  else r
                (acc.push nextRow, anyChanged || rowChanged)
              else
                (acc.push r, anyChanged)) (Array.mkEmpty s.localOrigins.size, false)
            let s' :=
              if changed then
                ({ s with localOrigins := nextOrigins }).enqueueNamedEvent
                  "orb-local-origins-changed" (.obj #[("id", .str missionId)])
              else
                { s with localOrigins := nextOrigins }
            ((s', changed), s')
          if originsChanged then persistOriginsSnapshot stSettled
          return .ok (some true)
    let det := ((String.fromUTF8? inspBody).getD "").trimAscii.toString.take 240 |>.toString
    if inspStatus == 409 && (det.splitOn "No active run on this computer").length > 1 then
      return .ok (some false)
    return .error s!"Could not inspect previous run ({inspStatus}): {det}"

private def beginCoreClientRunIfSupported
    (stRef : IO.Ref LocaldState)
    (missionId : String)
    (apiUrlRaw : String)
    (tokenRaw : String)
    (prompt : String)
    (cwd : String)
    (model : String)
    (svcTier? : Option String)
    (cyber : String)
    (sessionId? : Option String)
    : IO (Except String (Option (String × UInt64 × String))) := do
  match ← reconcileCoreClientRunIfSupported stRef missionId apiUrlRaw tokenRaw with
  | .error e => return .error e
  | .ok none => return .ok none
  | .ok (some _) =>
    let tok := tokenRaw.trimAscii.toString
    let apiUrl := apiUrlRaw.trimAscii.toString
    let clientUuid ← ensureMachineId stRef
    let st ← stRef.get
    let runSubPath := s!"/api/control/missions/{missionId}/client-run"
    let mut beginFields : Array (String × JVal) := #[
      ("op", .str "begin"),
      ("client_id", .str clientUuid),
      ("prompt", .str prompt),
      ("cwd", .str cwd),
      ("model", if model.isEmpty then .null else .str model),
      ("cyber_access", .str cyber)
    ]
    if let some stTier := svcTier? then
      if !stTier.trimAscii.toString.isEmpty then
        beginFields := beginFields.push ("service_tier", .str stTier)
    if let some sid := sessionId? then
      if !sid.trimAscii.toString.isEmpty then
        beginFields := beginFields.push ("session_id", .str sid)
    match ← postCoreJson st apiUrl tok runSubPath (.obj beginFields) with
    | .error e => return .error e
    | .ok (begStatus, begBody) =>
      -- Inspect already proved permit support. Never downgrade on a later error.
      let det := ((String.fromUTF8? begBody).getD "").trimAscii.toString.take 240 |>.toString
      if begStatus == 409 then
        return .error s!"Local launch rejected: 409: {det}"
      if !(200 ≤ begStatus && begStatus < 300) then
        return .error s!"{begStatus}: {det}"
      match parseBytes begBody with
      | .error e => return .error s!"Invalid client-run receipt JSON: {e}"
      | .ok begJv =>
        let some (coreRunId, coreGen) := OrbBin.ClaudeControl.clientRunPair? begJv
          | return .error "Invalid client-run receipt"
        let corePrompt := (begJv.fieldStr? "prompt").getD prompt
        return .ok (some (coreRunId, coreGen, corePrompt))

/-- Extract `(host, port)` from a proxy URL (`socks5h://user:pass@10.88.0.1:8318`, `http://[::1]:8080`)
    without exposing any credentials from the userinfo segment. -/
def parseProxyHostPort? (proxyUrl : String) : Option (String × UInt16) :=
  let raw := proxyUrl.trimAscii.toString
  if raw.isEmpty then none
  else
    let afterScheme := match raw.splitOn "://" with
      | _ :: rest =>
        if rest.isEmpty then raw else String.intercalate "://" rest
      | [] => raw
    let authority := ((afterScheme.splitOn "/").headD afterScheme).trimAscii.toString
    let hostPort := ((authority.splitOn "@").getLastD authority).trimAscii.toString
    if hostPort.isEmpty then none
    else if hostPort.startsWith "[" then
      match hostPort.splitOn "]:" with
      | [h, pStr] =>
        let host := (h.drop 1).trimAscii.toString
        match pStr.trimAscii.toString.toNat? with
        | some p => if !host.isEmpty && 1 ≤ p && p ≤ 65535 then some (host, UInt16.ofNat p) else none
        | none => none
      | _ => none
    else
      match hostPort.splitOn ":" with
      | [hostRaw, pStr] =>
        let host := hostRaw.trimAscii.toString
        match pStr.trimAscii.toString.toNat? with
        | some p => if !host.isEmpty && 1 ≤ p && p ≤ 65535 then some (host, UInt16.ofNat p) else none
        | none => none
      | _ => none

/-- Rewrite the `host:port` of an authenticated proxy URL (`socks5h://user:mac@10.88.0.1:8318` or
    `http://user:mac@10.88.0.1:8318`) while preserving its scheme and `<user>:<mac>@` credentials. -/
def rewriteProxyUrlHostPort (proxyUrl newHost : String) (newPort : UInt16) : Option String := do
  let raw := proxyUrl.trimAscii.toString
  guard (!raw.isEmpty && !newHost.isEmpty && newPort > 0)
  let schemeParts := raw.splitOn "://"
  let scheme ← schemeParts.head?
  let rest := String.intercalate "://" (schemeParts.drop 1)
  guard (!scheme.isEmpty && !rest.isEmpty)
  let pathParts := rest.splitOn "/"
  let authority ← pathParts.head?
  let pathTail := if pathParts.length > 1 then "/" ++ String.intercalate "/" (pathParts.drop 1) else ""
  let atParts := authority.splitOn "@"
  guard (atParts.length ≥ 2)
  let userInfo := String.intercalate "@" atParts.dropLast
  guard (!userInfo.isEmpty)
  let hostLit := if newHost.contains ':' && !newHost.startsWith "[" then s!"[{newHost}]" else newHost
  return s!"{scheme}://{userInfo}@{hostLit}:{newPort}{pathTail}"

private def rewriteProxyEnvHostPort (env : Array (String × String)) (newHost : String) (newPort : UInt16) :
    Option (Array (String × String)) := Id.run do
  let mut changed := false
  let mut out : Array (String × String) := Array.mkEmpty env.size
  for (k, v) in env do
    let ku := k.toUpper
    if (ku == "HTTPS_PROXY" || ku == "ALL_PROXY" || ku == "HTTP_PROXY") && !v.trimAscii.toString.isEmpty then
      match rewriteProxyUrlHostPort v newHost newPort with
      | some nextV =>
        changed := true
        out := out.push (k, nextV)
      | none => return none
    else
      out := out.push (k, v)
  return if changed then some out else none

private def nextWsMask4 : IO ByteArray := do
  match ← OrbNetLeaf.Crypto.randBytes 4 with
  | .ok b => if b.size == 4 then return b else return ByteArray.mk #[0x5a, 0x3c, 0x91, 0xe7]
  | .error _ => return ByteArray.mk #[0x5a, 0x3c, 0x91, 0xe7]

private def encodeMaskedWsBinary (payload : ByteArray) : IO ByteArray := do
  let mask ← nextWsMask4
  return (LeanSys.WebSocket.encodeFrame? { fin := true, opcode := .binary, payload := payload } (some mask)).getD ByteArray.empty

private def encodeMaskedWsPong (payload : ByteArray) : IO ByteArray := do
  let mask ← nextWsMask4
  return (LeanSys.WebSocket.encodeFrame? { fin := true, opcode := .pong, payload := payload } (some mask)).getD ByteArray.empty

private def encodeMaskedWsClose : IO ByteArray := do
  let mask ← nextWsMask4
  return (LeanSys.WebSocket.encodeFrame? { fin := true, opcode := .close, payload := ByteArray.empty } (some mask)).getD ByteArray.empty

private def nextWsSecKey : IO String := do
  let b0 ← nextWsMask4
  let b1 ← nextWsMask4
  let b2 ← nextWsMask4
  let b3 ← nextWsMask4
  return LeanSys.WebSocket.base64Encode (b0 ++ b1 ++ b2 ++ b3)

private def bridgeOneClientOverTlsWs
    (clientFd : LeanSys.Posix.Fd)
    (host : String) (port : UInt16) (wsPath tok : String)
    (stopping : IO.Ref Bool) : IO Unit := do
  let hdrs := #[("Authorization", s!"Bearer {tok}")]
  let wsKey ← nextWsSecKey
  let .ok (sess, initRx) ← OrbNetLeaf.TlsHttp.openHttps11WebSocketUpgrade
      host port wsPath wsKey hdrs true 8000 | return ()
  let some (wakeRfd, wakeWfd) ← OrbNetLeaf.TlsHttp.openTlsWakePipe
    | OrbNetLeaf.TlsHttp.closeTlsSession sess; return ()
  let closedFlag ← IO.mkRef false
  let readerTask ← IO.asTask (prio := .dedicated) do
    try
      while !(← stopping.get) && !(← closedFlag.get) do
        match ← LeanSys.Posix.pollReadable clientFd 250 with
        | .error _ => pure ()
        | .ok () =>
          let chunk ← LeanSys.Posix.readStreamChunk clientFd 16384
          if chunk.isEmpty then
            closedFlag.set true
            let cls ← encodeMaskedWsClose
            discard <| OrbNetLeaf.TlsHttp.writeTlsSessionAll sess cls
            OrbNetLeaf.TlsHttp.signalTlsWakePipe wakeWfd
            return ()
          let frm ← encodeMaskedWsBinary chunk
          if !(← OrbNetLeaf.TlsHttp.writeTlsSessionAll sess frm) then
            closedFlag.set true
            OrbNetLeaf.TlsHttp.signalTlsWakePipe wakeWfd
            return ()
    catch _ =>
      closedFlag.set true
      OrbNetLeaf.TlsHttp.signalTlsWakePipe wakeWfd
  try
    let mut rx := initRx
    let mut alive := true
    while alive && !(← stopping.get) do
      let mut more := true
      while more && alive do
        match LeanSys.WebSocket.decodeFramePrefix rx false with
        | .error _ =>
          alive := false
          more := false
        | .ok none =>
          more := false
        | .ok (some (frm, consumed)) =>
          rx := rx.extract consumed rx.size
          match frm.opcode with
          | .binary | .continuation | .text =>
            if !frm.payload.isEmpty then
              if !(← LeanSys.Posix.writeAll clientFd frm.payload false).isOk then
                alive := false
          | .ping =>
            let pong ← encodeMaskedWsPong frm.payload
            if !(← OrbNetLeaf.TlsHttp.writeTlsSessionAll sess pong) then alive := false
          | .close =>
            alive := false
          | .pong => pure ()
      if !alive || (← closedFlag.get) || (← stopping.get) then break
      let w ← OrbNetLeaf.TlsHttp.waitTlsSessionOrWake sess wakeRfd 250
      if w == 3 then
        alive := false
      else if w == 1 then
        match ← OrbNetLeaf.TlsHttp.readTlsSessionChunk sess 16384 100 with
        | .chunk c => rx := rx ++ c
        | .timeout => pure ()
        | _ => alive := false
  finally
    closedFlag.set true
    OrbNetLeaf.TlsHttp.closeTlsSession sess
    discard <| IO.wait readerTask
    OrbNetLeaf.TlsHttp.closeTlsWakePipe wakeRfd wakeWfd

private def bridgeOneClientOverLoopbackWs
    (clientFd : LeanSys.Posix.Fd)
    (host : String) (port : UInt16) (wsPath tok : String)
    (stopping : IO.Ref Bool) : IO Unit := do
  let hdrs := #[("Authorization", s!"Bearer {tok}")]
  let wsKey ← nextWsSecKey
  let .ok (wsFd, initRx) ← OrbNetLeaf.TlsHttp.openLoopbackHttp11WebSocketUpgrade
      host port wsPath wsKey hdrs 4000 | return ()
  try
    let mut rx := initRx
    let mut alive := true
    while alive && !(← stopping.get) do
      let mut more := true
      while more && alive do
        match LeanSys.WebSocket.decodeFramePrefix rx false with
        | .error _ =>
          alive := false
          more := false
        | .ok none =>
          more := false
        | .ok (some (frm, consumed)) =>
          rx := rx.extract consumed rx.size
          match frm.opcode with
          | .binary | .continuation | .text =>
            if !frm.payload.isEmpty then
              if !(← LeanSys.Posix.writeAll clientFd frm.payload false).isOk then
                alive := false
          | .ping =>
            let pong ← encodeMaskedWsPong frm.payload
            if !(← LeanSys.Posix.writeAll wsFd pong false).isOk then alive := false
          | .close =>
            alive := false
          | .pong => pure ()
      if !alive || (← stopping.get) then break
      let .ok ready ← LeanSys.Posix.pollFdSet #[clientFd, wsFd] 250 | break
      if ready.contains 0 then
        let chunk ← LeanSys.Posix.readStreamChunk clientFd 16384
        if chunk.isEmpty then
          let cls ← encodeMaskedWsClose
          discard <| LeanSys.Posix.writeAll wsFd cls false
          alive := false
        else
          let frm ← encodeMaskedWsBinary chunk
          if !(← LeanSys.Posix.writeAll wsFd frm false).isOk then alive := false
      if alive && ready.contains 1 then
        let c ← LeanSys.Posix.readStreamChunk wsFd 16384
        if c.isEmpty then alive := false
        else rx := rx ++ c
  finally
    discard <| LeanSys.Posix.closeFd wsFd

/-- Start a turn-scoped loopback proxy listener (`127.0.0.1:<ephemeralPort>`) that tunnels local
    `Core accounts` traffic over Core's authenticated HTTPS WebSocket relay
    (`GET /api/control/account-vpn-relay`) whenever direct mesh TCP (`10.88.0.1:8318`) is
    unreachable from this computer. Never permits non-loopback plaintext HTTP. -/
def startLocalCoreVpnBridge
    (apiUrlRaw tokenRaw : String)
    (env : Array (String × String)) : IO (Except String (Array (String × String) × IO Unit)) := do
  let apiUrl := apiUrlRaw.trimAscii.toString
  let cleanUrl := OrbBin.PosixExt.stripTrailingSlash apiUrl
  let origins : Array String ←
    if cleanUrl.toLower.startsWith "http://" then
      match parseOriginHostPort cleanUrl with
      | some (false, host, _, _) =>
        if host == "127.0.0.1" || host == "localhost" || host == "::1" then
          pure #[cleanUrl]
        else
          return .error "plaintext WebSocket VPN bridge allowed only on loopback"
      | _ => return .error "invalid Core URL for WebSocket VPN bridge"
    else if !cleanUrl.isEmpty && !cleanUrl.toLower.startsWith "https://" then
      return .error "invalid Core URL scheme for WebSocket VPN bridge"
    else
      pure (candidateOriginsFor apiUrl)
  let tok ←
    if cleanUrl.toLower.startsWith "http://" then
      pure tokenRaw.trimAscii.toString
    else
      freshSessionToken apiUrl tokenRaw.trimAscii.toString
  if tok.isEmpty then return .error "missing Core session token"
  let mut selected? : Option (Bool × String × UInt16 × String) := none
  let mut lastErr := "no reachable HTTPS Core origin for /api/control/account-vpn-relay"
  for orig in origins do
    if selected?.isNone then
      if let some (isTls, host, port, pfx) := parseOriginHostPort orig then
        let wsPath := pfx ++ "/api/control/account-vpn-relay"
        let hdrs := #[("Authorization", s!"Bearer {tok}")]
        let probeKey ← nextWsSecKey
        if isTls then
          match ← OrbNetLeaf.TlsHttp.openHttps11WebSocketUpgrade host port wsPath probeKey hdrs true 4000 with
          | .ok (sess, _) =>
            let cls ← encodeMaskedWsClose
            discard <| OrbNetLeaf.TlsHttp.writeTlsSessionAll sess cls
            OrbNetLeaf.TlsHttp.closeTlsSession sess
            selected? := some (true, host, port, wsPath)
          | .error e => lastErr := e
        else if host == "127.0.0.1" || host == "localhost" || host == "::1" then
          match ← OrbNetLeaf.TlsHttp.openLoopbackHttp11WebSocketUpgrade host port wsPath probeKey hdrs 2500 with
          | .ok (fd, _) =>
            let cls ← encodeMaskedWsClose
            discard <| LeanSys.Posix.writeAll fd cls false
            discard <| LeanSys.Posix.closeFd fd
            selected? := some (false, host, port, wsPath)
          | .error e => lastErr := e
  let some (useTls, upHost, upPort, wsPath) := selected?
    | return .error lastErr
  let .ok (listenFd, boundPort) ← LeanSys.Posix.tcpListen "127.0.0.1" 0 64
    | return .error "could not bind local loopback VPN bridge"
  let some rewrittenEnv := rewriteProxyEnvHostPort env "127.0.0.1" boundPort
    | do
      discard <| LeanSys.Posix.closeFd listenFd
      return .error "could not rewrite proxy environment for local VPN bridge"
  let stopping ← IO.mkRef false
  let loopTask ← IO.asTask (prio := .dedicated) do
    let workers ← IO.mkRef (#[] : Array (Task (Except IO.Error Unit)))
    try
      while !(← stopping.get) do
        let .ok clientFd ← LeanSys.Posix.tcpAcceptPoll listenFd 200 | continue
        let live ← (← workers.get).filterM (fun t => return !(← IO.hasFinished t))
        if live.size ≥ 24 || (← stopping.get) then
          discard <| LeanSys.Posix.closeFd clientFd
        else
          let liveTok ←
            if useTls then freshSessionToken apiUrl tok
            else pure tok
          let w ← IO.asTask (prio := .dedicated) do
            try
              if useTls then
                bridgeOneClientOverTlsWs clientFd upHost upPort wsPath liveTok stopping
              else
                bridgeOneClientOverLoopbackWs clientFd upHost upPort wsPath liveTok stopping
            finally
              discard <| LeanSys.Posix.closeFd clientFd
          workers.set (live.push w)
    finally
      discard <| LeanSys.Posix.closeFd listenFd
      for w in ← workers.get do discard <| IO.wait w
  let stopBridge : IO Unit := do
    stopping.set true
    discard <| IO.wait loopTask
  return .ok (rewrittenEnv, stopBridge)

/-- Fast TCP preflight on Core's account VPN relay (`HTTPS_PROXY` / `ALL_PROXY`, typically
    `10.88.0.1:8318` on `wg-leanmesh0`) before spawning `agy` or a Google AI Plan CLI turn.
    Prevents a 15s hang and opaque `"authentication failed or timed out"` (and avoids reporting a
    false account failure to `/antigravity-outcome`) when the laptop's mesh tunnel is unreachable. -/
def verifyCoreProxyReachable (env : Array (String × String)) (timeoutMs : UInt32 := 1500)
    (isPlanModel : Bool := false) :
    IO (Except String Unit) := do
  let proxy? :=
    (env.find? (fun (k, v) =>
      let ku := k.toUpper
      (ku == "HTTPS_PROXY" || ku == "ALL_PROXY" || ku == "HTTP_PROXY") && !v.trimAscii.toString.isEmpty)).map Prod.snd
  let some rawProxy := proxy? | return .ok ()
  let some (host, port) := parseProxyHostPort? rawProxy
    | return .error "Core accounts: Orb Core returned an invalid account VPN relay address."
  match ← OrbNetLeaf.TlsHttp.tcpConnectTimed host port timeoutMs with
  | .ok fd =>
    discard <| LeanSys.Posix.closeFd fd
    return .ok ()
  | .error _ =>
    let action :=
      if isPlanModel then "switch to a non-Google AI Ultra plan model"
      else "switch this conversation to Local login"
    return .error s!"Core accounts: cannot reach Orb Core's account VPN relay ({host}:{port}) from this computer. Check your Lean-Mesh connection (wg-leanmesh0) or {action}."

/-- This turn's Core-accounts setup. Core scopes the token to a mission it knows, so a new
    mission is first recorded on Core (the same sync that would otherwise follow the launch). -/
private def prepareCoreAccountsTurn
    (stRef : IO.Ref LocaldState) (cmd missionId harness model apiUrlRaw tokenRaw : String)
    (harnessBin : String := "") (clientBuild : String := "") :
    IO (Except String OrbBin.HarnessProxy.HarnessProxySetup) := do
  let apiUrl := apiUrlRaw.trimAscii.toString
  let tok := tokenRaw.trimAscii.toString
  if tok.isEmpty then return .error "Core accounts: sign in to Orb Core first, or use Local login."
  if cmd == "local_origin_launch" then
    syncLocalOriginToCore stRef missionId apiUrl tok 1
    let st ← stRef.get
    let some row := st.localOrigins.find? (fun r => r.id == missionId)
      | return .error "Core accounts: the new mission was lost before launch."
    if row.ackedSeq == 0 then
      let why := row.syncError.getD "it could not be saved to Orb Core"
      return .error s!"Core accounts: this mission has to be on Orb Core first ({why})."
  let st ← stRef.get
  let stateRoot := match resolveOrbStateDir st with
    | some d => (d / "core-accounts").toString
    | none =>
      let h := if st.homeDir.trimAscii.toString.isEmpty then "/tmp" else st.homeDir.trimAscii.toString
      s!"{h}/.orb/core-accounts"
  let post : CorePost := fun path body => postCoreJson st apiUrl tok path body
  match ← coreAccountsSetup post harness model apiUrl stateRoot missionId harnessBin clientBuild with
  | .error e => return .error e
  | .ok setup =>
    match ← verifyCoreProxyReachable setup.env 1200 (isPlanModel := OrbBin.GoogleAiPlan.isPlanModel model) with
    | .ok () => return .ok setup
    | .error msg =>
      match ← startLocalCoreVpnBridge apiUrl tok setup.env with
      | .ok (bridgedEnv, stopBridge) =>
        return .ok { setup with env := bridgedEnv, stopRelay? := some stopBridge }
      | .error _ =>
        if let some home := setup.loginHome? then
          removeAntigravityLogin home
        if setup.planLease?.isSome then
          -- Local mesh + WebSocket relay preflight failed before spawning the harness;
          -- release the lease without blaming Core's Google AI Ultra plan account.
          discard <| finishCorePlanTurn post harness setup none
        return .error msg

/-- A new mission whose Core-accounts setup failed. Once Core shows it, it is recorded there as
    failed (with the reason) instead of staying active; otherwise it is dropped as before. -/
private def failCoreAccountsOrigin (stRef : IO.Ref LocaldState) (missionId apiUrl tok err : String) : IO Unit := do
  let synced := (← stRef.get).localOrigins.any (fun r => r.id == missionId && r.ackedSeq > 0)
  if !synced then
    stRef.modify fun s =>
      { s with
        localOrigins := s.localOrigins.filter (fun r => r.id != missionId)
        bindingsEntries := s.bindingsEntries.filter (fun (k, _) => k != missionId) }
    return
  let iso := formatUtcIso8601 (← OrbBin.PosixExt.nowEpoch)
  let stFail ← stRef.modifyGet fun s =>
    let rows := s.localOrigins.map fun r =>
      if r.id == missionId then
        { r with localRunActive := false, localSyncPending := true, syncSeq := r.syncSeq + 1,
                 status := "failed", statusMessage := some err, updatedAt := iso }
      else r
    let s' := ({ s with localOrigins := rows }).enqueueNamedEvent "orb-local-origins-changed" (.obj #[("id", .str missionId)])
    (s', s')
  persistOriginsSnapshot stFail
  persistBindingsSnapshot stFail
  syncLocalOriginToCore stRef missionId apiUrl tok 2

/-- Execute `local_machine_transfer` operations confined to a canonical workspace root. -/
private def handleLocalMachineTransfer (stRef : IO.Ref LocaldState) (args : JVal) : IO (Except String JVal) := do
  ensurePersistedBindingsLoaded stRef
  let st ← stRef.get
  let missionId := ((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "mission_id")).getD ""
  let transferId := ((args.fieldStr? "transferId").orElse (fun _ => args.fieldStr? "transfer_id")).getD "default"
  let side := (args.fieldStr? "side").getD "source"
  let opObj := (args.field? "operation").getD (.obj #[])
  let op := (opObj.fieldStr? "op").getD ""
  let resolveRoot : IO (Except String String) := do
    if side == "destination" then
      let baseDir : System.FilePath :=
        match resolveOrbStateDir st with
        | some d => d / "local-workspaces" / s!"transfer-{sanitizeSlug transferId}"
        | none =>
          let h := if st.homeDir.trimAscii.toString.isEmpty then "/tmp" else st.homeDir.trimAscii.toString
          System.FilePath.mk h / ".orb" / "local-workspaces" / s!"transfer-{sanitizeSlug transferId}"
      IO.FS.createDirAll baseDir
      match ← canonicalizeExistingPath? baseDir.toString with
      | some rp =>
        stRef.modify fun s =>
          if s.grantedBrowseRoots.contains rp then s else { s with grantedBrowseRoots := s.grantedBrowseRoots.push rp }
        return .ok rp
      | none => return .error "Could not resolve transfer destination workspace"
    else
      let cwd? := (st.bindingsEntries.find? (fun (k, _) => k == missionId)).bind (fun (_, bv) => bv.fieldStr? "cwd")
        |>.orElse (fun _ => (st.localOrigins.find? (fun o => o.id == missionId)).map (·.workingDirectory))
      let some rawCwd := cwd? | return .error "The source workspace is unavailable on this computer."
      match ← canonicalizeExistingPath? rawCwd with
      | some rp =>
        if rp == "/" then return .error "Refusing root filesystem in machine transfer"
        return .ok rp
      | none => return .error "Source workspace directory does not exist"
  let rootReal ← match ← resolveRoot with
    | .ok r => pure r
    | .error e => return .error e
  let rootFp := System.FilePath.mk rootReal
  let collectWorkspaceFiles : IO (Array (String × Nat × String × Bool) × Array JVal × Nat) := do
    let mut files : Array (String × Nat × String × Bool) := #[]
    let mut skipped : Array JVal := #[]
    let mut protectedCount : Nat := 0
    let mut stack : Array String := #[""]
    while !stack.isEmpty && files.size < 5000 do
      let relDir := stack.back!
      stack := stack.pop
      let curFp := if relDir.isEmpty then rootFp else rootFp / relDir
      let entries ← try curFp.readDir catch _ => pure #[]
      for ent in entries do
        let name := ent.fileName
        if !name.isEmpty && name != "." && name != ".." && name != "node_modules" && name != ".lake" && name != "target" then
          let relPath := if relDir.isEmpty then name else s!"{relDir}/{name}"
          if isSecretRelPath relPath then
            protectedCount := protectedCount + 1
            skipped := skipped.push (.obj #[("path", .str relPath), ("reason", .str "protected")])
          else
            let lst ← OrbBin.PosixExt.statPath ent.path.toString
            if lst.isSymlink then
              skipped := skipped.push (.obj #[("path", .str relPath), ("reason", .str "symlink")])
            else if lst.isDir then
              if let some subReal ← canonicalizeExistingPath? ent.path.toString then
                if isCanonicalWithinRoot subReal rootReal then
                  stack := stack.push relPath
            else if lst.isReg then
              if let some fReal ← canonicalizeExistingPath? ent.path.toString then
                if isCanonicalWithinRoot fReal rootReal then
                  let raw ← try IO.FS.readBinFile (System.FilePath.mk fReal) catch _ => pure ByteArray.empty
                  let sha := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes raw)
                  let exec := (lst.mode &&& 0o111) != 0
                  files := files.push (relPath, raw.size, sha, exec)
    let sorted := files.qsort (fun a b => a.1 < b.1)
    return (sorted, skipped, protectedCount)
  match op with
  | "inventory" =>
    let (files, _, protectedCount) ← collectWorkspaceFiles
    let totalBytes := files.foldl (fun acc (_, b, _, _) => acc + b) 0
    let rows : Array JVal := (files.take 200).map fun (p, b, _, _) =>
      .obj #[("path", .str p), ("folder", .bool false), ("state", .str "moved"), ("bytes", JVal.nat b), ("files", JVal.nat 1)]
    return .ok (.obj #[
      ("rows", .arr rows),
      ("bytes", JVal.nat totalBytes),
      ("files", JVal.nat files.size),
      ("truncated", .bool (files.size > 200)),
      ("protected", JVal.nat protectedCount),
      ("limits", .obj #[("bytes", JVal.nat (512 * 1024 * 1024)), ("files", JVal.nat 5000)])
    ])
  | "select" =>
    return .ok (.obj #[("ok", .bool true)])
  | "snapshot" =>
    let (files, skipped, _) ← collectWorkspaceFiles
    let totalBytes := files.foldl (fun acc (_, b, _, _) => acc + b) 0
    let filesJson : Array JVal := files.map fun (p, b, sha, exec) =>
      .obj #[("path", .str p), ("bytes", JVal.nat b), ("sha256", .str sha), ("executable", .bool exec)]
    return .ok (.obj #[
      ("files", .arr filesJson),
      ("excluded", .arr #[]),
      ("bytes", JVal.nat totalBytes),
      ("links", .arr #[]),
      ("skipped", .arr skipped)
    ])
  | "stage" =>
    let manifest := (opObj.field? "manifest").getD (.obj #[])
    let mfiles := (manifest.fieldArr? "files").getD #[]
    let mut received : Array (String × JVal) := #[]
    for mf in mfiles do
      if let some p := (mf.fieldStr? "path").bind isSafeRelSubpath then
        let fp := rootFp / p
        let lst ← OrbBin.PosixExt.statPath fp.toString
        if lst.exists_ && lst.isReg && !lst.isSymlink then
          let m ← try pure (some (← fp.metadata)) catch _ => pure none
          if let some meta_ := m then
            received := received.push (p, JVal.nat meta_.byteSize.toNat)
    let manifestBytes ← IO.FS.writeFile (rootFp / ".orb-transfer-manifest.json") (renderCompact manifest)
    let _ := manifestBytes
    return .ok (.obj #[("sealed", .bool false), ("received", .obj received)])
  | "read" =>
    let some rel := (opObj.fieldStr? "path").bind isSafeRelSubpath
      | return .error "Invalid transfer file path"
    let offset := (opObj.fieldNat? "offset").getD 0
    let target := rootFp / rel
    let lst ← OrbBin.PosixExt.statPath target.toString
    if !lst.exists_ || !lst.isReg || lst.isSymlink then
      return .error "Transfer source file missing or symlink"
    let some realTarget ← canonicalizeExistingPath? target.toString
      | return .error "Cannot canonicalize transfer source file"
    if !isCanonicalWithinRoot realTarget rootReal then
      return .error "Transfer source file escapes workspace root"
    let h ← IO.FS.Handle.mk (System.FilePath.mk realTarget) .read
    h.rewind
    let mut skipped : Nat := 0
    while skipped < offset do
      let step := min (offset - skipped) 1048576
      let chunk ← h.read step.toUSize
      if chunk.isEmpty then skipped := offset else skipped := skipped + chunk.size
    let block ← h.read (1048576 : USize)
    return .ok (.obj #[("data", .str (OrbBin.PosixExt.base64Encode block))])
  | "write" =>
    let some rel := (opObj.fieldStr? "path").bind isSafeRelSubpath
      | return .error "Invalid transfer write path"
    if isSecretRelPath rel then
      return .error "Refusing to write protected path"
    let offset := (opObj.fieldNat? "offset").getD 0
    let dataB64 := (opObj.fieldStr? "data").getD ""
    let some rawBytes := OrbBin.PosixExt.base64Decode? dataB64
      | return .error "Invalid base64 block in transfer write"
    let target := rootFp / rel
    if let some parent := target.parent then
      IO.FS.createDirAll parent
      let some parentReal ← canonicalizeExistingPath? parent.toString
        | return .error "Cannot resolve transfer destination directory"
      if !isCanonicalWithinRoot parentReal rootReal then
        return .error "Transfer destination parent escapes workspace root"
    let lst ← OrbBin.PosixExt.statPath target.toString
    if lst.isSymlink then
      return .error "Refusing to overwrite symlink in transfer destination"
    if offset == 0 || !lst.exists_ then
      IO.FS.writeBinFile target rawBytes
    else
      let existing ← IO.FS.readBinFile target
      let prefixBytes := if existing.size > offset then existing.extract 0 offset else existing
      IO.FS.writeBinFile target (prefixBytes ++ rawBytes)
    return .ok (.obj #[("written", JVal.nat rawBytes.size)])
  | "verify" =>
    let manifestPath := rootFp / ".orb-transfer-manifest.json"
    let mut totalBytes := 0
    let mut fileCount := 0
    let mut digestInput := ""
    if (← manifestPath.pathExists) then
      let mraw ← IO.FS.readFile manifestPath
      if let .ok mjv := OrbBin.Json.parse mraw then
        for mf in (mjv.fieldArr? "files").getD #[] do
          if let some rel := (mf.fieldStr? "path").bind isSafeRelSubpath then
            let expectedSha := (mf.fieldStr? "sha256").getD ""
            let exec := (mf.fieldBool? "executable").getD false
            let fp := rootFp / rel
            let lst ← OrbBin.PosixExt.statPath fp.toString
            if !lst.exists_ || !lst.isReg || lst.isSymlink then
              return .error s!"Missing transferred file: {rel}"
            let bytes ← IO.FS.readBinFile fp
            let actualSha := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes bytes)
            if !expectedSha.isEmpty && actualSha != expectedSha.toLower then
              return .error s!"Digest mismatch on transferred file: {rel}"
            if exec then
              discard <| OrbBin.PosixExt.chmod fp.toString 0o755
            totalBytes := totalBytes + bytes.size
            fileCount := fileCount + 1
            digestInput := digestInput ++ s!"{rel}:{actualSha}\n"
      try IO.FS.removeFile manifestPath catch _ => pure ()
    let digest := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes digestInput.toUTF8)
    return .ok (.obj #[
      ("root", .str rootReal),
      ("bytes", JVal.nat totalBytes),
      ("files", JVal.nat fileCount),
      ("digest", .str digest)
    ])
  | "check_source" =>
    return .ok (.obj #[("ok", .bool true), ("root", .str rootReal)])
  | _ =>
    return .error s!"Unsupported machine transfer operation: {op}"

/-- Injectable effects; production always uses the saved origin and native lock/signer. -/
structure PendingRequestIO where
  unlocked : IO Bool
  request : String → String → String → Array (String × String) → IO (Except String JVal)
  publicKey : IO (Except String String)
  sign : String → IO (Except String String)

def pendingLockOutputUnlocked (code : UInt32) (out : String) : Bool :=
  code == 0 && out.trimAscii.toString == "false"

private def pendingNativeIO (st : LocaldState) : PendingRequestIO where
  unlocked := do
    if st.hostOs != "linux" then return false
    try
      let out ← IO.Process.output { cmd := "omarchy-shell", args := #["lock", "isLocked"] }
      return pendingLockOutputUnlocked out.exitCode out.stdout
    catch _ => return false
  request := fun method path body extra => do
    let base := (st.connectionJson.fieldStr? "api_url").getD ""
    let token := (st.connectionJson.fieldStr? "token").getD ""
    let some (true, host, port, pfx) := parseOriginHostPort base
      | return .error "Pending requests require a saved HTTPS connection"
    if token.isEmpty then return .error "Pending requests require a saved token"
    let headers := #[("Authorization", s!"Bearer {token}"), ("Content-Type", "application/json")] ++ extra
    -- One origin, one attempt, including the mutation. No transport failover.
    match ← OrbNetLeaf.TlsHttp.httpsRequest method host port (pfx ++ path) headers body.toUTF8 (2 * 1024 * 1024) true 15000 with
    | .error e => return .error e
    | .ok response =>
      if response.status < 200 || response.status >= 300 then
        return .error s!"Pending requests HTTP {response.status}"
      return OrbBin.Json.parse (String.fromUTF8! response.body)
  publicKey := do
    let some bin := st.signerBin? | return .error "Approval signer unavailable"
    match ← runOrbSigner bin (resolveApprovalKeyArgs st "public") with
    | .error (_, e) => return .error e
    | .ok j => return .ok ((j.fieldStr? "public_key").getD "")
  sign := fun payload => do
    let some bin := st.signerBin? | return .error "Approval signer unavailable"
    match ← signViaOrbSignerServer bin (resolveApprovalKeyPath st) 0 payload with
    | .error (2, _) => return .error "cancelled"
    | .error (_, e) => return .error e
    | .ok j => return .ok ((j.fieldStr? "signature").getD "")

private def withPendingRequestIO (stRef : IO.Ref LocaldState) (effects? : Option PendingRequestIO)
    (run : PendingRequestIO → IO Bool → ExceptT String IO JVal) : IO (Except String JVal) := do
  let origin ← stRef.get
  let fx := effects?.getD (pendingNativeIO origin)
  let unchanged : IO Bool := do
    let now ← stRef.get
    return now.connectionGeneration == origin.connectionGeneration &&
      renderCompact now.connectionJson == renderCompact origin.connectionJson
  try (run fx unchanged).run catch _ => return .error "Pending request operation failed"

private def sendSignedApproval (stRef : IO.Ref LocaldState) (fx : PendingRequestIO)
    (unchanged : IO Bool) (method path body summary : String) : ExceptT String IO JVal := do
  let pk ← ExceptT.mk fx.publicKey
  unless !pk.isEmpty do throw "Approval key unavailable"
  unless ← unchanged do throw "Connection changed during approval"
  let devices ← ExceptT.mk (fx.request "GET" "/api/approvals/devices" "" #[])
  let matching := ((devices.fieldArr? "devices").getD #[]).filter (fun d => d.fieldStr? "public_key" == some pk)
  unless matching.size == 1 do throw "Approval key is not uniquely enrolled"
  let device := (matching[0]!.fieldStr? "id").getD ""
  unless isCanonicalUuid device do throw "Invalid approval device"
  unless ← unchanged do throw "Connection changed during approval"
  let challenge ← ExceptT.mk (fx.request "POST" "/api/approvals/challenge"
    (renderCompact (.obj #[("method", .str method), ("path", .str path), ("body", .str body),
       ("summary", .str summary)])) #[])
  unless ← unchanged do throw "Connection changed during approval"
  let cid := (challenge.fieldStr? "challenge_id").getD ""
  let payload := (challenge.fieldStr? "payload").getD ""
  let lines := payload.splitOn "\n" |>.toArray
  let hash := LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes body.toUTF8)
  unless !cid.isEmpty && cid.toList.all (fun c => c.isAlphanum || c == '-') && lines.size == 6 &&
      lines[0]! == "paloma-approval-v1" && lines[1]! == cid && lines[2]! == method ++ " " ++ path &&
      lines[3]! == hash && lines[4]!.toNat?.isSome && lines[5]! == summary do
    throw "Malformed or mismatched approval challenge"
  unless ← fx.unlocked do throw "Session locked or lock state unavailable"
  unless ← unchanged do throw "Connection changed during approval"
  let signature ← ExceptT.mk (fx.sign payload)
  stRef.modify fun s => { s with approvalGraceUntil := 0 }
  unless ← fx.unlocked do throw "Session locked or lock state unavailable"
  unless ← unchanged do throw "Connection changed during approval"
  unless !signature.isEmpty && signature.toList.all (fun c => c.isAlphanum || c == '+' || c == '/' || c == '=' || c == '-' || c == '_') do
    throw "Invalid approval signature"
  let result ← ExceptT.mk (fx.request method path body #[("X-Paloma-Approval", s!"{cid}.{device}.{signature}")])
  unless ← unchanged do throw "Connection changed during approval"
  return result

private def pendingRequests (stRef : IO.Ref LocaldState) (approve : Bool) (args : JVal)
    (effects? : Option PendingRequestIO) : IO (Except String JVal) :=
  withPendingRequestIO stRef effects? fun fx unchanged => do
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    let kind := (args.fieldStr? "kind").getD ""
    let id := (args.fieldStr? "id").getD ""
    let digest := (args.fieldStr? "expected_digest").getD ""
    if approve then
      unless #["secret", "privilege", "mission_access"].contains kind do throw "Invalid pending request kind"
      unless isCanonicalUuid id do throw "Invalid pending request id"
      unless digest.length == 64 && digest.toList.all (fun c => c.isDigit || (c >= 'a' && c <= 'f')) do
        throw "Invalid expected_digest"
    unless ← unchanged do throw "Connection changed during approval"
    let queue ← ExceptT.mk (fx.request "GET" "/api/approvals/queue" "" #[])
    unless ← unchanged do throw "Connection changed during approval"
    let some items := queue.fieldArr? "items" | throw "Malformed approval queue"
    unless approve do
      unless ← fx.unlocked do throw "Session locked or lock state unavailable"
      unless ← unchanged do throw "Connection changed during approval"
      return queue
    let selected := items.filter (fun i => i.fieldStr? "kind" == some kind && i.fieldStr? "id" == some id)
    unless selected.size == 1 do throw "Pending request missing or ambiguous"
    let item := selected[0]!
    unless item.fieldStr? "digest" == some digest do throw "Pending request changed; refresh before approving"
    let tier := (item.fieldStr? "tier").getD ""
    -- Temporary local restrictions: Core's batch secret handler only grants read,
    -- and its privilege digest does not bind a multi-unit grant completely.
    if kind == "secret" && tier != "read" then
      throw "Secret approvals other than read are unavailable until Core batch approval is fixed"
    if kind == "privilege" then
      let some request := item.field? "request" | throw "Malformed privilege request"
      match request.field? "allowed_units" with
      | none | some .null => pure ()
      | some (.arr units) =>
        if units.size > 1 then throw "Multi-unit privilege approval is unavailable until Core digest binding is fixed"
      | _ => throw "Malformed privilege allowed_units"
    let cleanSummaryField := fun (s : String) => (s.replace "\n" " " |>.replace "\r" " ").trimAscii.toString
    let target := cleanSummaryField ((item.fieldStr? "target").getD "")
    let reason := cleanSummaryField ((item.fieldStr? "reason").getD "")
    let summary := s!"Approve {kind}: tier={cleanSummaryField tier}; target={target}; reason={reason} ({id})"
    let some risk := item.fieldStr? "risk" | throw "Malformed approval risk"
    unless #["routine", "elevated", "critical"].contains risk do throw "Malformed approval risk"
    let body := renderCompact (.obj #[("items", .arr #[.obj #[("kind", .str kind), ("id", .str id), ("digest", .str digest)]]),
      ("confirm_critical", .bool (risk == "critical"))])
    sendSignedApproval stRef fx unchanged "POST" "/api/approvals/approve-all" body summary

private def pendingDecisionAnswer (stRef : IO.Ref LocaldState) (args : JVal)
    (effects? : Option PendingRequestIO) : IO (Except String JVal) :=
  withPendingRequestIO stRef effects? fun fx unchanged => do
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    let id := (args.fieldStr? "id").getD ""
    unless isCanonicalUuid id do throw "Invalid pending decision id"
    let some choice := args.fieldStr? "choice" | throw "Missing decision choice"
    unless !choice.trimAscii.toString.isEmpty do throw "Invalid decision choice"
    let proceedNow ← match args.field? "proceed_now" with
      | none => pure false
      | some (.bool value) => pure value
      | _ => throw "Invalid proceed_now"
    unless ← unchanged do throw "Connection changed during decision"
    let queue ← ExceptT.mk (fx.request "GET" "/api/approvals/queue" "" #[])
    let some items := queue.fieldArr? "items" | throw "Malformed approval queue"
    let matching := items.filter (fun item => item.fieldStr? "kind" == some "decision" && item.fieldStr? "id" == some id)
    unless matching.size == 1 do throw "Pending decision missing or ambiguous"
    let item := matching[0]!
    let some missionId := item.fieldStr? "mission_id" | throw "Malformed decision mission"
    let some digest := item.fieldStr? "digest" | throw "Malformed decision digest"
    if (args.field? "mission_id").isSome && args.fieldStr? "mission_id" != some missionId then
      throw "Pending decision mission changed"
    if (args.field? "expected_digest").isSome && args.fieldStr? "expected_digest" != some digest then
      throw "Pending decision changed"
    let some options := item.fieldArr? "options" | throw "Malformed decision options"
    unless options.any (fun option => option.asStr? == some choice) do throw "Choice not offered by decision"
    if proceedNow && (item.fieldBool? "reversible" != some true || item.fieldStr? "default_choice" != some choice) then
      throw "Proceed now requires a reversible decision and its default choice"
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    unless ← unchanged do throw "Connection changed during decision"
    let body := renderCompact (.obj #[("choice", .str choice), ("expected_digest", .str digest),
      ("proceed_now", .bool proceedNow)])
    let result ← ExceptT.mk (fx.request "POST" s!"/api/approvals/decisions/{id}/answer" body #[])
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    unless ← unchanged do throw "Connection changed during decision"
    return result

private def pendingDecisionMode (stRef : IO.Ref LocaldState) (setMode : Bool) (args : JVal)
    (effects? : Option PendingRequestIO) : IO (Except String JVal) :=
  withPendingRequestIO stRef effects? fun fx unchanged => do
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    unless ← unchanged do throw "Connection changed during decision mode operation"
    let path := "/api/approvals/decision-mode"
    let result ← if setMode then
      let some mode := args.fieldStr? "decisionAutoMode" | throw "Missing decision mode"
      unless mode == "focus" || mode == "afk" do throw "Invalid decision mode"
      let some timeout := args.fieldNat? "decisionTimeoutSeconds" | throw "Invalid decision timeout"
      let body := renderCompact (.obj #[("decisionAutoMode", .str mode), ("decisionTimeoutSeconds", JVal.nat timeout)])
      sendSignedApproval stRef fx unchanged "PUT" path body s!"Set decision mode to {mode} ({timeout} seconds)"
    else
      ExceptT.mk (fx.request "GET" path "" #[])
    unless ← fx.unlocked do throw "Session locked or lock state unavailable"
    unless ← unchanged do throw "Connection changed during decision mode operation"
    return result

/-- The prompt an interrupted local turn resumes with (also sent by the desktop, `resumePrompt`). -/
def interruptedTurnPrompt : String :=
  "Your previous turn was interrupted before it finished. Check what is already done, then continue from there. Do not redo finished work."

/-- The resume prompt for a turn whose harness session cannot be resumed (it died before the
    harness reported one): the harness starts a new conversation, so it gets the conversation so
    far (the last 30 messages, each at most 4000 characters) instead of a bare "continue". -/
def resumeWithHistoryPrompt (hist : Array JVal) : String := Id.run do
  let msgs := hist.filterMap fun m => do
    let role ← m.fieldStr? "role"
    let content := ((m.fieldStr? "content").getD "").trimAscii.toString
    if content.isEmpty || content == interruptedTurnPrompt then none
    else some (role, if content.length > 4000 then (content.take 4000).toString ++ " […]" else content)
  let recent := if msgs.size > 30 then msgs.extract (msgs.size - 30) msgs.size else msgs
  if recent.isEmpty then return interruptedTurnPrompt
  let mut out := "Your previous turn was interrupted before it finished, and its session could not be resumed, " ++
    "so this is a new session. The conversation so far:\n"
  for (role, content) in recent do
    out := out ++ s!"\n[{if role == "user" then "User" else "Assistant"}]\n{content}\n"
  return out ++ "\nCheck what is already done in the working directory, then continue from where it stopped. " ++
    "Do not redo finished work."

private def handleLocalLaunch (stRef : IO.Ref LocaldState) (cmd : String) (args : JVal) :
    IO (Except String JVal) := do
  ensurePersistedBindingsLoaded stRef true
  ensurePersistedOriginsLoaded stRef
  let curSt ← stRef.get
  let reqObj := (args.field? "request").getD args
  let harness := (reqObj.fieldStr? "harness").getD ""
  let binPath := (reqObj.fieldStr? "bin").getD ""
  let cwd := (reqObj.fieldStr? "cwd").getD "."
  let prompt := (reqObj.fieldStr? "prompt").getD (((args.field? "draft").bind (·.fieldStr? "prompt")).getD "")
  let rawModel := (reqObj.fieldStr? "model").getD ""
  -- "core": run on Core's provider accounts. A follow-up turn keeps the mission's choice.
  let bindingId := (((reqObj.fieldStr? "id").orElse (fun _ => args.fieldStr? "id")).getD "").trimAscii.toString
  let accountSource := parseAccountSource <|
    ((reqObj.fieldStr? "account_source").orElse (fun _ => reqObj.fieldStr? "accountSource")).getD
      (((curSt.bindingsEntries.find? (fun (k, _) => k == bindingId)).bind
        (fun (_, bv) => bv.fieldStr? "accountSource")).getD "")
  let onCoreAccounts := accountSource == "core"
  let model ←
    -- A Google AI Ultra plan model is the harness's own provider: passed through as chosen.
    if OrbBin.GoogleAiPlan.isPlanModel rawModel then
      pure rawModel.trimAscii.toString
    -- On Core accounts the model is a Core catalog id, not one from this computer's OpenCode.
    else if harness == "opencode" && !onCoreAccounts then
      let homeOv? := if curSt.homeDir.trimAscii.toString.isEmpty then none else some curSt.homeDir.trimAscii.toString
      let reqMdl? := if rawModel.trimAscii.toString.isEmpty then none else some rawModel
      let (defModel?, provNames, cfgModels) ← OrbBin.ClaudeControl.readLocalOpenCodeConfigInfo homeOv?
      let firstChoice := (OrbBin.ClaudeControl.resolveOpenCodeModelForLocal
        reqMdl? defModel? (provNames.map Prod.fst) cfgModels).getD rawModel
      let needsCliProbe :=
        defModel?.isNone && cfgModels.isEmpty && !binPath.trimAscii.toString.isEmpty &&
        (let t := rawModel.trimAscii.toString
         t.isEmpty || t.startsWith "builtin/" || t.startsWith "sandboxed-sh/" || !(t.contains '/'))
      if needsCliProbe then
        match ← OrbBin.ClaudeControl.probeOpenCodeModels binPath homeOv? with
        | .ok probed =>
          let probedIds := probed.map Prod.fst
          pure ((OrbBin.ClaudeControl.resolveOpenCodeModelForLocal reqMdl? probedIds[0]? #[] probedIds).getD firstChoice)
        | .error _ => pure firstChoice
      else
        pure firstChoice
    else
      pure rawModel
  if let some why := OrbBin.GoogleAiPlan.refusal? harness model (← OrbBin.PosixExt.nowEpoch).toNat then
    return .error why
  let effort? := (reqObj.fieldStr? "effort").filter (!·.trimAscii.toString.isEmpty)
  let svcTier? := (reqObj.fieldStr? "service_tier").orElse (fun _ => reqObj.fieldStr? "serviceTier")
  let sessionId? := ((reqObj.fieldStr? "session_id").orElse (fun _ => reqObj.fieldStr? "sessionId")).filter (!·.trimAscii.toString.isEmpty)
  let planMode := (reqObj.fieldBool? "planMode").getD ((reqObj.fieldBool? "plan_mode").getD false)
  let permModeStr := ((reqObj.fieldStr? "permission_mode").orElse (fun _ => reqObj.fieldStr? "permissionMode")).getD "bypassPermissions"
  let permMode := OrbBin.ClaudeControl.parsePermissionMode permModeStr
  let worktreeMode := ((reqObj.fieldStr? "worktree_mode").orElse (fun _ => reqObj.fieldStr? "worktreeMode")).getD "local"
  let cyber := (reqObj.fieldStr? "cyberAccess").getD ((reqObj.fieldStr? "cyber_access").getD "automatic")
  let rawImgs := ((reqObj.fieldArr? "image_paths").orElse (fun _ => reqObj.fieldArr? "imagePaths")).getD #[]
  let imgPaths := rawImgs.filterMap JVal.asStr?
  let hasImgs := !imgPaths.isEmpty
  let mut selectedSkills : Array (String × String × UInt8) := #[]
  if !harness.isEmpty then
    let home? ← do
      match ← OrbBin.PosixExt.firstEnvNonEmpty ["ORB_SKILLS_TEST_HOME", "HOME"] with
      | some h => pure (some h)
      | none => pure (if curSt.homeDir.isEmpty then none else some curSt.homeDir)
    if let some home := home? then
      match ← selectLocalSkillsIn (System.FilePath.mk home) (System.FilePath.mk cwd) harness prompt with
      | .error e => return .error e
      | .ok sel => selectedSkills := sel
    if harness == "codex" then
      if let .error e := validateLocalCodexLaunch prompt model cyber hasImgs then
        return .error e
  let mut deliveredPrompt := withLocalSkillDirective prompt selectedSkills
  let rawRunUuid ← randomUuidV4
  let mut runReceiptId := (OrbBin.PosixExt.parseUuidCanonical? rawRunUuid).getD rawRunUuid
  let targetMissionId ←
    if cmd == "local_origin_launch" then
      let rawId ← randomUuidV4
      pure ((OrbBin.PosixExt.parseUuidCanonical? rawId).getD rawId)
    else
      let rid := ((reqObj.fieldStr? "id").orElse (fun _ => args.fieldStr? "id")).getD ""
      pure (if rid.trimAscii.toString.isEmpty then runReceiptId else rid.trimAscii.toString)

  let shouldSpawnProcess := !binPath.trimAscii.toString.isEmpty || ((reqObj.fieldBool? "spawn").getD false)
  if shouldSpawnProcess && cmd == "local_run_launch" then
    let mgr ← ensureWarmManager stRef
    if let some activeRs ← OrbBin.ClaudeControl.getRunState? mgr targetMissionId then
      if !activeRs.done then
        return .error "This mission is still running locally or waiting for your answer."

  let connObj := (args.field? "connection").getD args
  let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD curSt.bridge.configuredTarget
  let tokRaw := (connObj.fieldStr? "token").getD ""

  let mut nextGen : UInt64 ← stRef.modifyGet fun s =>
    let prevGen := ((s.runGenerations.find? (fun (k, _) => k == targetMissionId)).map Prod.snd).getD 0
    let g := prevGen + 1
    let others := s.runGenerations.filter (fun (k, _) => k != targetMissionId)
    (g, { s with runGenerations := others.push (targetMissionId, g) })

  -- Google AI Ultra plan models borrow Core's lent sign-in whenever connected to Core, even on a
  -- local mission whose default account source is "local".
  let needsCoreSetup := onCoreAccounts ||
    (OrbBin.GoogleAiPlan.isPlanModel model && !epRaw.trimAscii.toString.isEmpty && !tokRaw.trimAscii.toString.isEmpty)
  let mut preflightCoreSetup? : Option OrbBin.HarnessProxy.HarnessProxySetup := none
  if shouldSpawnProcess && !harness.isEmpty && needsCoreSetup && cmd == "local_run_launch" then
    match ← prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath
        (((connObj.fieldStr? "client_build").getD "").trimAscii.toString) with
    | .ok setup => preflightCoreSetup? := some setup
    | .error e => return .error e

  let mut acquiredCoreReceipt := false
  if cmd == "local_run_launch" then
    match ← beginCoreClientRunIfSupported stRef targetMissionId epRaw tokRaw prompt cwd model svcTier? cyber sessionId? with
    | .error e =>
      if let some setup := preflightCoreSetup? then
        setup.stopRelay
      if let some home := preflightCoreSetup?.bind (·.loginHome?) then
        removeAntigravityLogin home
      return .error e
    | .ok none => pure ()
    | .ok (some (coreRunId, coreGen, corePrompt)) =>
      acquiredCoreReceipt := true
      runReceiptId := coreRunId
      nextGen := coreGen
      deliveredPrompt := withLocalSkillDirective corePrompt selectedSkills
      stRef.modify fun s =>
        let others := s.runGenerations.filter (fun (k, _) => k != targetMissionId)
        { s with runGenerations := others.push (targetMissionId, coreGen) }
  if cmd == "local_origin_launch" then
    let initIso := formatUtcIso8601 (← OrbBin.PosixExt.nowEpoch)
    let draftObj := (args.field? "draft").getD (.obj #[])
    let title := ((draftObj.fieldStr? "title").orElse (fun _ => reqObj.fieldStr? "title")).getD "Local Mission"
    let proj := ((draftObj.fieldStr? "project").orElse (fun _ => reqObj.fieldStr? "project")).getD ""
    let draftPrompt := ((draftObj.fieldStr? "prompt").orElse (fun _ => reqObj.fieldStr? "prompt")).getD prompt
    let folder? := ((draftObj.fieldStr? "folder").orElse (fun _ => reqObj.fieldStr? "folder")).filter (!·.isEmpty)
    let rawTags := ((draftObj.fieldArr? "tags").getD #[]).filterMap (·.asStr?)
    let tags := if rawTags.contains "placement:client" then rawTags else rawTags.push "placement:client"
    let ep := normalizeEndpointKey epRaw
    let backendName := if harness.isEmpty then "opencode" else harness
    let initEntry : LocalOriginEntry := {
      id := targetMissionId
      runId := runReceiptId
      endpoint := ep
      title := title
      status := "active"
      backend := backendName
      workingDirectory := cwd
      rawPrompt := draftPrompt
      deliveredPrompt := deliveredPrompt
      localSyncPending := true
      localRunActive := true
      syncSeq := 1
      ackedSeq := 0
      project := proj
      folder := folder?
      tags := tags
      modelOverride := if model.isEmpty then none else some model
      modelEffort := effort?
      serviceTier := if backendName == "codex" then svcTier? else none
      cyberAccess := if backendName == "codex" then some cyber else none
      createdAt := initIso
      updatedAt := initIso
      history := #[.obj #[("role", .str "user"), ("content", .str draftPrompt)]]
    }
    stRef.modify fun s =>
      let kept := s.localOrigins.filter (fun r => r.id != targetMissionId)
      { s with localOrigins := kept.push initEntry }
  else
    let resumeIso := formatUtcIso8601 (← OrbBin.PosixExt.nowEpoch)
    let displayPrompt := ((reqObj.fieldStr? "display_prompt").orElse (fun _ => reqObj.fieldStr? "displayPrompt")).getD prompt
    let messageId? := ((reqObj.fieldStr? "message_id").orElse (fun _ => reqObj.fieldStr? "messageId")).map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    let cleanDisplay := displayPrompt.trimAscii.toString
    let autoResumePrompt := interruptedTurnPrompt
    let (stResumed, originChanged) ← stRef.modifyGet fun s =>
      let found := s.localOrigins.any (fun r => r.id == targetMissionId)
      let nextOrigins := s.localOrigins.map fun r =>
        if r.id == targetMissionId then
          let lastUserMatch :=
            match r.history.back? with
            | some lastJv =>
              lastJv.fieldStr? "role" == some "user" &&
              ((match messageId? with | some mid => lastJv.fieldStr? "id" == some mid | none => false) ||
               (lastJv.fieldStr? "content").map (·.trimAscii.toString) == some cleanDisplay)
            | none => false
          let userEntryFields : Array (String × JVal) :=
            match messageId? with
            | some mid => #[("id", .str mid), ("role", .str "user"), ("content", .str displayPrompt)]
            | none => #[("role", .str "user"), ("content", .str displayPrompt)]
          let nextHist :=
            if !cleanDisplay.isEmpty && cleanDisplay != autoResumePrompt && !lastUserMatch then
              r.history.push (.obj userEntryFields)
            else
              r.history
          { r with
            localRunActive := true
            status := "active"
            statusMessage := none
            syncError := none
            modelOverride := if model.isEmpty then r.modelOverride else some model
            syncSeq := if r.localSyncPending then r.syncSeq + 1 else r.syncSeq
            updatedAt := resumeIso
            history := nextHist }
        else r
      let s' :=
        if found then
          ({ s with localOrigins := nextOrigins }).enqueueNamedEvent "orb-local-origins-changed" (.obj #[("id", .str targetMissionId)])
        else
          { s with localOrigins := nextOrigins }
      ((s', found), s')
    if originChanged then persistOriginsSnapshot stResumed

  let mut effectiveWorkingDir := cwd
  let mut activeSessionId? := sessionId?
  -- An interrupted turn resumes its harness session. With none to resume, the harness would start
  -- a new conversation that only says "continue" (7223fda8, 10 Dec 2026: the agent answered that
  -- there was no prior turn), so it gets the conversation so far.
  if prompt.trimAscii.toString == interruptedTurnPrompt && sessionId?.isNone then
    let hist := (((← stRef.get).localOrigins.find? (·.id == targetMissionId)).map (·.history)).getD #[]
    deliveredPrompt := deliveredPrompt.replace interruptedTurnPrompt (resumeWithHistoryPrompt hist)
  -- The Core account this turn runs on (Antigravity on Core accounts), shown by the desktop.
  let mut coreAccount? : Option String := none
  if !binPath.trimAscii.toString.isEmpty && !harness.isEmpty then
    let mut preFields : Array (String × JVal) := #[
      ("harness", .str harness),
      ("bin", .str binPath),
      ("cwd", .str cwd),
      ("planMode", .bool planMode),
      ("permissionMode", .str permMode.toUiWire)
    ]
    if !model.isEmpty then preFields := preFields.push ("model", .str model)
    if let some eff := effort? then preFields := preFields.push ("effort", .str eff)
    if let some sid := sessionId? then preFields := preFields.push ("sessionId", .str sid)
    if onCoreAccounts then preFields := preFields.push ("accountSource", .str "core")
    let preVal := JVal.obj preFields
    stRef.modify fun s =>
      let kept := s.bindingsEntries.filter (fun (k, _) => k != targetMissionId)
      { s with bindingsEntries := kept.push (targetMissionId, preVal) }
  if shouldSpawnProcess && !harness.isEmpty then
    let mgr ← ensureWarmManager stRef
    let settledAcquired := acquiredCoreReceipt
    let settledRunId := runReceiptId
    let settledGen := nextGen
    -- Antigravity on Core accounts: the account and the home holding its lent login.
    let lentLoginRef ← IO.mkRef (none : Option (String × String))
    -- A Google AI Ultra plan turn on Core accounts: the setup holding its lent sign-in.
    let planTurnRef ← IO.mkRef (none : Option OrbBin.HarnessProxy.HarnessProxySetup)
    -- Turn-scoped local HTTPS VPN bridge teardown (when `10.88.0.1:8318` was bridged over HTTPS WS).
    let relayStopRef ← IO.mkRef (pure () : IO Unit)
    let releaseRelayStop : IO Unit := do
      let stop ← relayStopRef.modifyGet fun f => (f, pure ())
      stop
    let planSwitchCountRef ← IO.mkRef (0 : Nat)
    let tokenRenewalCountRef ← IO.mkRef (0 : Nat)
    let agFailoverCountRef ← IO.mkRef (0 : Nat)
    let codexCoreFallbackRef ← IO.mkRef false
    let heldExpiredErrRef ← IO.mkRef (none : Option JVal)
    -- Buffer terminal `{ state: ... }` output events until `onTurnFinished` confirms no
    -- automatic failover/retry (Google AI Plan rotation, Antigravity token renewal/rotation,
    -- Codex Core-proxy fallback) will replace this attempt; otherwise `followLocal` settles
    -- Core's client-run receipt as `failed` while Attempt #2 is already running on the same receipt.
    let heldTerminalEvRef ← IO.mkRef (none : Option JVal)
    let latestSidTrackRef ← IO.mkRef sessionId?
    let clientBuildStr := ((connObj.fieldStr? "client_build").getD "").trimAscii.toString
    let cbsRef ← IO.mkRef ({} : OrbBin.ClaudeControl.HarnessCallbacks)
    let cbs : OrbBin.ClaudeControl.HarnessCallbacks := {
      onOutputEvent := fun ev => do
        if let some sid := (ev.fieldStr? "session_id").filter (!·.isEmpty) then
          latestSidTrackRef.set (some sid)
        let isRecoverableTokenExpiry :=
          onCoreAccounts && harness == "antigravity" &&
          ev.fieldStr? "type" == some "error" &&
          (((ev.fieldStr? "error").orElse (fun _ => ev.fieldStr? "message")).getD "").contains "[orb:token_expired]"
        if (ev.field? "state").isSome then
          heldTerminalEvRef.set (some ev)
        else if isRecoverableTokenExpiry && (← tokenRenewalCountRef.get) < 6 then
          heldExpiredErrRef.set (some ev)
        else
          stRef.modify fun s => s.publishChannelEvent "local_agents" ev (some targetMissionId)
          notifySseWakeups
      onControlRequest := fun ctrlReq => do
        let payload := JVal.obj #[
          ("id", .str ctrlReq.requestId),
          ("method", .str ctrlReq.method),
          ("params", ctrlReq.uiParams)
        ]
        stRef.modify fun s =>
          let curEp := ((s.toolHub.findRun? targetMissionId).map (·.currentEpoch)).getD 1
          match s.toolHub.admitSlot targetMissionId curEp ctrlReq.requestId payload false with
          | .ok (_, _, nextHub) =>
            ({ s with toolHub := nextHub }).publishInteractionSnapshot targetMissionId
          | .error _ => s
        notifySseWakeups
      onTurnFinished := fun finalRs => do
        let finIso := formatUtcIso8601 (← OrbBin.PosixExt.nowEpoch)
        let termStatus := terminalStatusForLocalRun finalRs
        let mut cleanTurnErr := finalRs.error?.map (·.trimAscii.toString) |>.filter (!·.isEmpty)
        -- A Google AI Ultra plan turn on Core accounts: the refreshed sign-in and the outcome go
        -- back to Core, and the sign-in leaves this computer.
        if let some plan ← planTurnRef.get then
          planTurnRef.set none
          releaseRelayStop
          let stPost ← stRef.get
          let acknowledged ← finishCorePlanTurn (fun path body => postCoreJson stPost epRaw.trimAscii.toString tokRaw.trimAscii.toString path body)
            harness plan cleanTurnErr
          -- Google refused the lent sign-in (monthly allowance used, sign in again, not eligible)
          -- before the turn produced anything: Core parked or marked it, so the same turn runs again
          -- at once on the next account Core lends. Preserve the final refusal for the UI and receipt.
          let switches ← planSwitchCountRef.get
          if acknowledged && !finalRs.blocksPlanReplay && switches < 8 && OrbBin.GoogleAiPlan.switchesAccount cleanTurnErr then
            planSwitchCountRef.set (switches + 1)
            match ← prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath clientBuildStr with
            | .ok nextSetup =>
              planTurnRef.set (some nextSetup)
              relayStopRef.set nextSetup.stopRelay
              let cbsNow ← cbsRef.get
              -- A fast replacement may finish before startHarnessTurn returns.
              let previous ← heldTerminalEvRef.modifyGet fun ev => (ev, none)
              match ← OrbBin.ClaudeControl.startHarnessTurn
                  mgr targetMissionId harness (nextSetup.bin?.getD binPath) finalRs.cwd deliveredPrompt nextGen
                  nextSetup.model effort? sessionId?
                  permMode worktreeMode imgPaths cbsNow none nextSetup.env nextSetup.args
                  (receiptRunId? := if settledAcquired then some settledRunId else none) with
              | .ok _ => return ()
              | .error e =>
                heldTerminalEvRef.set previous
                planTurnRef.set none
                releaseRelayStop
                let stNext ← stRef.get
                discard <| finishCorePlanTurn (fun path body => postCoreJson stNext epRaw.trimAscii.toString tokRaw.trimAscii.toString path body)
                  harness nextSetup (some e)
                cleanTurnErr := some e
            | .error e => cleanTurnErr := some e
        if let some sid := finalRs.sessionId?.filter (!·.isEmpty) then
          latestSidTrackRef.set (some sid)
        -- Seamless mid-turn OAuth access-token renewal for long local Core-account Antigravity turns:
        -- when the 60m short-lived access token expires (`[orb:token_expired]`), fetch a fresh Core grant
        -- and `--resume` the existing `agy` session without exposing a refresh token or failing the turn.
        let resumeSid? ← latestSidTrackRef.get
        let renewCount ← tokenRenewalCountRef.get
        if onCoreAccounts && harness == "antigravity" && renewCount < 6 &&
            cleanTurnErr.any (·.contains "[orb:token_expired]") && resumeSid?.isSome then
          releaseRelayStop
          if let some (_, prevHome) ← lentLoginRef.get then
            removeAntigravityLogin prevHome
            lentLoginRef.set none
          tokenRenewalCountRef.set (renewCount + 1)
          match ← prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath clientBuildStr with
          | .ok renewedSetup =>
            relayStopRef.set renewedSetup.stopRelay
            if let some home := renewedSetup.loginHome? then
              lentLoginRef.set (some ((renewedSetup.accountId?.getD ""), home))
            heldExpiredErrRef.set none
            let renewCbs ← cbsRef.get
            let renewModel? := renewedSetup.model
            let resumePrompt := "Continue from where this turn paused when the temporary OAuth access token expired."
            match ← OrbBin.ClaudeControl.startHarnessTurn
                mgr targetMissionId harness (renewedSetup.bin?.getD binPath) finalRs.cwd resumePrompt nextGen
                renewModel? effort? resumeSid?
                permMode worktreeMode #[] renewCbs none renewedSetup.env renewedSetup.args
                (receiptRunId? := if settledAcquired then some settledRunId else none) with
            | .ok _ =>
              heldTerminalEvRef.set none
              return ()
            | .error _ =>
              releaseRelayStop
              if let some (_, h) ← lentLoginRef.get then
                removeAntigravityLogin h
                lentLoginRef.set none
          | .error _ => pure ()
        if let some heldEv ← heldExpiredErrRef.get then
          heldExpiredErrRef.set none
          stRef.modify fun s => s.publishChannelEvent "local_agents" heldEv (some targetMissionId)
          notifySseWakeups
        -- The lent login lives only for the turn. Report any failure synchronously so Core parks
        -- the refused account (quota, verification, terms, model unavailable) BEFORE any retry.
        -- When the turn produced no output and failed on a per-account Antigravity error, rotate
        -- immediately to the next available account (up to 8 accounts) just like Google AI Plan.
        if let some (acctId, home) ← lentLoginRef.get then
          releaseRelayStop
          removeAntigravityLogin home
          lentLoginRef.set none
          if let some err := cleanTurnErr then
            let stPost ← stRef.get
            discard <| postCoreJson stPost epRaw.trimAscii.toString tokRaw.trimAscii.toString
              s!"/api/control/missions/{targetMissionId}/antigravity-outcome"
              (.obj #[("account_id", .str acctId), ("model", .str model), ("error", .str err)])
            let agFailovers ← agFailoverCountRef.get
            let isRotatableAgErr :=
              OrbBin.ClaudeControl.isAntigravityQuotaError err ||
              OrbBin.ClaudeControl.isAntigravityVerificationError err ||
              OrbBin.ClaudeControl.isAntigravityTosBan err ||
              OrbBin.ClaudeControl.isAntigravityModelUnavailable err
            if !finalRs.stopping && onCoreAccounts && harness == "antigravity" &&
                agFailovers < 8 && isRotatableAgErr && finalRs.text.trimAscii.isEmpty then
              agFailoverCountRef.set (agFailovers + 1)
              match ← prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath clientBuildStr with
              | .ok nextSetup =>
                relayStopRef.set nextSetup.stopRelay
                if let some nextHome := nextSetup.loginHome? then
                  lentLoginRef.set (some ((nextSetup.accountId?.getD ""), nextHome))
                let nextCbs ← cbsRef.get
                match ← OrbBin.ClaudeControl.startHarnessTurn
                    mgr targetMissionId harness (nextSetup.bin?.getD binPath) finalRs.cwd deliveredPrompt nextGen
                    nextSetup.model effort? sessionId?
                    permMode worktreeMode imgPaths nextCbs none nextSetup.env nextSetup.args
                    (receiptRunId? := if settledAcquired then some settledRunId else none) with
                | .ok _ =>
                  heldTerminalEvRef.set none
                  return ()
                | .error _ =>
                  releaseRelayStop
                  if let some (_, h) ← lentLoginRef.get then
                    removeAntigravityLogin h
                    lentLoginRef.set none
              | .error _ => pure ()
        releaseRelayStop
        -- When a local Codex turn (e.g. local ChatGPT account) rejects a model such as
        -- `gpt-6.3-astra` ("not supported when using Codex with a ChatGPT account") and Core
        -- is connected, retry once through Core's Codex proxy (which uses Core's Pro/ProMax
        -- pool or configured OpenAI API key) so the user's message succeeds seamlessly.
        if let some err := cleanTurnErr then
          let errLo := err.toLower
          let isCodexChatGptModelUnsupported :=
            (errLo.splitOn "not supported when using codex with a chatgpt account").length > 1 ||
            ((errLo.splitOn "model is not supported").length > 1 && (errLo.splitOn "chatgpt account").length > 1)
          let alreadyFallback ← codexCoreFallbackRef.get
          if !finalRs.stopping && !onCoreAccounts && harness == "codex" &&
              !alreadyFallback && isCodexChatGptModelUnsupported &&
              !finalRs.resumed && sessionId?.isNone &&
              finalRs.text.trimAscii.isEmpty &&
              !epRaw.trimAscii.isEmpty && !tokRaw.trimAscii.isEmpty then
            codexCoreFallbackRef.set true
            match ← prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath clientBuildStr with
            | .ok nextSetup =>
              let nextCbs ← cbsRef.get
              match ← OrbBin.ClaudeControl.startHarnessTurn
                  mgr targetMissionId harness (nextSetup.bin?.getD binPath) finalRs.cwd deliveredPrompt nextGen
                  nextSetup.model effort? none
                  permMode worktreeMode imgPaths nextCbs none nextSetup.env nextSetup.args
                  (receiptRunId? := if settledAcquired then some settledRunId else none)
                  (freshSession := true) with
              | .ok _ =>
                heldTerminalEvRef.set none
                return ()
              | .error _ => codexCoreFallbackRef.set false
            | .error _ => codexCoreFallbackRef.set false
        let usedCoreFallback ← codexCoreFallbackRef.get
        if let some termEv ← heldTerminalEvRef.modifyGet fun prev => (prev, none) then
          let terminal := if cleanTurnErr == finalRs.error? then termEv else
            termEv.setField "state" { finalRs with error? := cleanTurnErr }.toPollJVal
          stRef.modify fun s => s.publishChannelEvent "local_agents" terminal (some targetMissionId)
          notifySseWakeups
        let (stFin, bindChangedFin) ← stRef.modifyGet fun (s : LocaldState) =>
          let nextOrigins := s.localOrigins.map fun row =>
            if row.id == targetMissionId then
              let nextHist :=
                if finalRs.text.trimAscii.toString.isEmpty then row.history
                else row.history.push (.obj #[("role", .str "assistant"), ("content", .str finalRs.text)])
              let keepSyncPending := cmd == "local_origin_launch" || row.localSyncPending
              { row with
                localRunActive := false
                localSyncPending := keepSyncPending
                syncSeq := if keepSyncPending then row.syncSeq + 1 else row.syncSeq
                syncText := if keepSyncPending then finalRs.text else row.syncText
                statusMessage := if termStatus == "failed" then cleanTurnErr else none
                status := termStatus
                updatedAt := finIso
                history := nextHist }
            else row
          let (nextBinds, bChanged) :=
            match finalRs.sessionId? with
            | none => (s.bindingsEntries, false)
            | some sid =>
              let updated := s.bindingsEntries.map fun (bk, (bv : JVal)) =>
                if bk != targetMissionId then (bk, bv) else
                  let binding := if usedCoreFallback then JVal.setField bv "accountSource" (.str "core") else bv
                  (bk, JVal.setField binding "sessionId" (.str sid))
              (updated, s.bindingsEntries.any (fun (bk, _) => bk == targetMissionId))
          let sBase := ({ s with localOrigins := nextOrigins, bindingsEntries := nextBinds }).enqueueNamedEvent
            "orb-local-origins-changed" (.obj #[("id", .str targetMissionId)])
          let s' :=
            if bChanged then
              let nextRev := sBase.bindingsRevision + 1
              let nextSnap : JVal := .obj #[("revision", JVal.nat nextRev), ("bindings", .obj nextBinds)]
              ({ sBase with bindingsRevision := nextRev }).publishChannelEvent "local_bindings" nextSnap
            else
              sBase
          ((s', bChanged), s')
        persistOriginsSnapshot stFin
        if bindChangedFin then persistBindingsSnapshot stFin
        notifySseWakeups
        let needsCoreSync :=
          !tokRaw.trimAscii.toString.isEmpty &&
          stFin.localOrigins.any (fun r => r.id == targetMissionId && r.localSyncPending && r.ackedSeq < r.syncSeq)
        if needsCoreSync then
          discard <| IO.asTask do
            syncLocalOriginToCore stRef targetMissionId epRaw tokRaw 2
        else if settledAcquired && !tokRaw.trimAscii.toString.isEmpty && epRaw.trimAscii.toString.startsWith "https://" then
          discard <| IO.asTask do
            discard <| settleCoreClientRunReceipt
              stFin targetMissionId epRaw.trimAscii.toString tokRaw.trimAscii.toString
              settledRunId settledGen termStatus finalRs.text finalRs.activities finalRs.stopping
              cleanTurnErr
            let hook ← postSettleInboxSyncHookRef.get
            hook stRef (.obj #[("connection", .obj #[("api_url", .str epRaw), ("token", .str tokRaw)])])
    }
    cbsRef.set cbs
    let mut proxySetup : OrbBin.HarnessProxy.HarnessProxySetup := {}
    if needsCoreSetup then
      let setupRes ← match preflightCoreSetup? with
        | some ready => pure (.ok ready)
        | none =>
          prepareCoreAccountsTurn stRef cmd targetMissionId harness model epRaw tokRaw binPath
            (((connObj.fieldStr? "client_build").getD "").trimAscii.toString)
      match setupRes with
      | .ok setup =>
        proxySetup := setup
        coreAccount? := setup.account?
        relayStopRef.set setup.stopRelay
        if let some home := setup.loginHome? then
          lentLoginRef.set (some ((setup.accountId?.getD ""), home))
        if setup.planLease?.isSome then planTurnRef.set (some setup)
      | .error e =>
        if acquiredCoreReceipt then
          let stSettle ← stRef.get
          discard <| settleCoreClientRunReceipt stSettle targetMissionId epRaw.trimAscii.toString
            tokRaw.trimAscii.toString runReceiptId nextGen "failed" (errorMessage? := some e)
        if cmd == "local_origin_launch" then
          failCoreAccountsOrigin stRef targetMissionId epRaw.trimAscii.toString tokRaw.trimAscii.toString e
        else
          let (stRoll, changedRoll) ← stRef.modifyGet fun s =>
            let hit := s.localOrigins.any (fun r => r.id == targetMissionId)
            let rows := s.localOrigins.map fun r =>
              if r.id == targetMissionId then { r with localRunActive := false, status := "awaiting_user", statusMessage := some e } else r
            let s' := if hit then ({ s with localOrigins := rows }).enqueueNamedEvent "orb-local-origins-changed" (.obj #[("id", .str targetMissionId)]) else s
            ((s', hit), s')
          if changedRoll then persistOriginsSnapshot stRoll
        return .error e
    let turnModel? := if needsCoreSetup then proxySetup.model else (if model.isEmpty then none else some model)
    match ← OrbBin.ClaudeControl.startHarnessTurn
        mgr targetMissionId harness (proxySetup.bin?.getD binPath) cwd deliveredPrompt nextGen
        turnModel? effort? sessionId?
        permMode worktreeMode imgPaths cbs none proxySetup.env proxySetup.args
        (receiptRunId? := if acquiredCoreReceipt then some runReceiptId else none) with
    | .error e =>
      releaseRelayStop
      if let some home := proxySetup.loginHome? then removeAntigravityLogin home
      if proxySetup.planLease?.isSome then
        planTurnRef.set none
        let stPost ← stRef.get
        discard <| finishCorePlanTurn (fun path body => postCoreJson stPost epRaw.trimAscii.toString tokRaw.trimAscii.toString path body)
          harness proxySetup (some e)
      if acquiredCoreReceipt then
        let stSettle ← stRef.get
        discard <| settleCoreClientRunReceipt stSettle targetMissionId epRaw.trimAscii.toString tokRaw.trimAscii.toString runReceiptId nextGen
      if cmd == "local_origin_launch" then
        stRef.modify fun s =>
          { s with
            localOrigins := s.localOrigins.filter (fun r => r.id != targetMissionId)
            bindingsEntries := s.bindingsEntries.filter (fun (k, _) => k != targetMissionId) }
      return .error e
    | .ok rs =>
      effectiveWorkingDir := rs.cwd
      activeSessionId? := rs.sessionId?.orElse (fun _ => sessionId?)

  let cwdCanon? ← canonicalizeExistingPath? effectiveWorkingDir
  if !binPath.trimAscii.toString.isEmpty && !harness.isEmpty then
    let mut bindFields : Array (String × JVal) := #[
      ("harness", .str harness),
      ("bin", .str binPath),
      ("cwd", .str effectiveWorkingDir),
      ("planMode", .bool planMode),
      ("permissionMode", .str permMode.toUiWire)
    ]
    if !model.isEmpty then bindFields := bindFields.push ("model", .str model)
    if let some eff := effort? then bindFields := bindFields.push ("effort", .str eff)
    if onCoreAccounts then bindFields := bindFields.push ("accountSource", .str "core")
    if let some acct := coreAccount? then bindFields := bindFields.push ("coreAccount", .str acct)
    let latestSid? ← do
      if let some s := activeSessionId? then pure (some s)
      else
        let mgr ← ensureWarmManager stRef
        pure ((← OrbBin.ClaudeControl.getRunState? mgr targetMissionId).bind (·.sessionId?))
    let stBind ← stRef.modifyGet fun s =>
      let existingSid? :=
        (s.bindingsEntries.find? (fun (k, _) => k == targetMissionId)).bind (fun (_, bv) => bv.fieldStr? "sessionId")
      let mergedSid? := latestSid?.orElse (fun _ => existingSid?)
      let finalFields := match mergedSid? with
        | some sid => bindFields.push ("sessionId", .str sid)
        | none => bindFields
      let bindVal := JVal.obj finalFields
      let filtered := s.bindingsEntries.filter (fun (k, _) => k != targetMissionId)
      let nextEntries := filtered.push (targetMissionId, bindVal)
      let nextRev := s.bindingsRevision + 1
      let nextSnap : JVal := .obj #[("revision", JVal.nat nextRev), ("bindings", .obj nextEntries)]
      let sPub := ({ s with bindingsRevision := nextRev, bindingsEntries := nextEntries }).publishChannelEvent "local_bindings" nextSnap
      (sPub, sPub)
    persistBindingsSnapshot stBind

  if let some rp := cwdCanon? then
    if rp != "/" then
      stRef.modify fun s =>
        if s.grantedBrowseRoots.contains rp then s else { s with grantedBrowseRoots := s.grantedBrowseRoots.push rp }

  if cmd == "local_origin_launch" then
    let (stAfter, retJson) ← stRef.modifyGet fun s =>
      let nextOrigins := s.localOrigins.map fun r =>
        if r.id == targetMissionId then { r with workingDirectory := effectiveWorkingDir } else r
      let s' := { s with localOrigins := nextOrigins }
      let outJv := (nextOrigins.find? (fun r => r.id == targetMissionId)).map LocalOriginEntry.toMissionJson |>.getD (.obj #[])
      ((s', outJv), s')
    persistOriginsSnapshot stAfter
    if !tokRaw.trimAscii.toString.isEmpty then
      discard <| IO.asTask do
        syncLocalOriginToCore stRef targetMissionId epRaw tokRaw 2
    return .ok retJson
  return .ok (.obj #[
    ("ok", .bool true),
    ("command", .str cmd),
    ("run_id", .str runReceiptId),
    ("generation", JVal.uint64 nextGen),
    ("generation_decimal", .str (toString nextGen)),
    ("legacy", .bool (!acquiredCoreReceipt)),
    ("cwd", .str effectiveWorkingDir),
    ("delivered_prompt", .str deliveredPrompt)
  ])

private def dispatchRpcCommandCore (stRef : IO.Ref LocaldState) (cmd : String) (args : JVal)
    (pendingIO? : Option PendingRequestIO := none) : IO (Except String JVal) := do
  let st ← stRef.get
  match cmd with
  | "plugin:app|version" =>
    let ver := (← OrbBin.PosixExt.getEnvNonEmpty "ORB_APP_VERSION").getD "0.13.0"
    return .ok (.str ver)
  | "desktop_bootstrap" =>
    let shardCountU8 : UInt8 := UInt8.ofNat st.bridge.shardPorts.size
    if verifySseShardConfig shardCountU8 st.bridge.proxyPort != 1 ||
       !allShardPortsValid st.rpcPort st.bridge.proxyPort st.bridge.shardPorts then
      return .error "invalid SSE shard configuration"
    let connVal : JVal ← do
      match connectionFilePath? st with
      | none => pure st.connectionJson
      | some path =>
        if !(← path.pathExists) then pure st.connectionJson
        else
          try
            let raw ← IO.FS.readFile path
            match OrbBin.Json.parse raw.trimAscii.toString with
            | .ok jv =>
              noteConnection stRef jv
              pure jv
            | .error _ => pure st.connectionJson
          catch _ => pure st.connectionJson
    let connVal := webviewConnection connVal
    let sinceRev? := args.fieldStr? "since_rev"
    let prefsRes ← uiPrefsMutex.atomically do
      readUiPrefsFromDisk (uiPrefsFilePath? st)
    let prefsVal : JVal :=
      match prefsRes with
      | .error _ => .obj #[("unchanged", .bool false), ("rev", .str ""), ("exists", .bool false), ("prefs", .obj #[])]
      | .ok (prefsObj, rev, existed) =>
        if existed && sinceRev? == some rev then
          .obj #[("unchanged", .bool true), ("rev", .str rev), ("exists", .bool true)]
        else
          .obj #[("unchanged", .bool false), ("rev", .str rev), ("exists", .bool existed), ("prefs", prefsObj)]
    let explicitUrl := ((args.fieldStr? "apiUrl").orElse (fun _ => args.fieldStr? "api_url")).getD ""
    let savedUrl := ((connVal.fieldStr? "api_url").orElse (fun _ => connVal.fieldStr? "apiUrl")).getD ""
    let rawUrl := if !explicitUrl.trimAscii.toString.isEmpty then explicitUrl else savedUrl
    let cleanUrl := OrbBin.PosixExt.stripTrailingSlash rawUrl.trimAscii.toString
    let nextBridge ← stRef.modifyGet fun s =>
      if cleanUrl.startsWith "https://" && !(cleanUrl.toList.any (fun c => c.toNat ≤ 0x20 || c.toNat == 0x7F)) then
        let b := { s.bridge with configuredTarget := cleanUrl, failoverOrigins := candidateOriginsFor cleanUrl }
        (b, { s with bridge := b })
      else
        (s.bridge, s)
    if let some pool := st.h2Pool? then
      if let some primaryOrig := nextBridge.failoverOrigins[0]? then
        if let some (true, host, port, _) := parseOriginHostPort primaryOrig then
          pool.prewarm host port true 6000
    return .ok (.obj #[
      ("connection", connVal),
      ("prefs", prefsVal),
      ("transport", nextBridge.toJson)
    ])
  | "transport_bridge_configure" =>
    let shardCountU8 : UInt8 := UInt8.ofNat st.bridge.shardPorts.size
    if verifySseShardConfig shardCountU8 st.bridge.proxyPort != 1 ||
       !allShardPortsValid st.rpcPort st.bridge.proxyPort st.bridge.shardPorts then
      return .error "invalid SSE shard configuration"
    let rawUrl := ((args.fieldStr? "apiUrl").orElse (fun _ => args.fieldStr? "api_url")).getD ""
    let cleanUrl := OrbBin.PosixExt.stripTrailingSlash rawUrl.trimAscii.toString
    let nextBridge ← stRef.modifyGet fun s =>
      if cleanUrl.startsWith "https://" && !(cleanUrl.toList.any (fun c => c.toNat ≤ 0x20 || c.toNat == 0x7F)) then
        let b := { s.bridge with configuredTarget := cleanUrl, failoverOrigins := candidateOriginsFor cleanUrl }
        (b, { s with bridge := b })
      else
        (s.bridge, s)
    -- Non-blocking TLS 1.3 HTTP/2 prewarm on primary origin so user's first click/send pays 0 handshake RTTs
    if let some pool := st.h2Pool? then
      if let some primaryOrig := nextBridge.failoverOrigins[0]? then
        if let some (true, host, port, _) := parseOriginHostPort primaryOrig then
          pool.prewarm host port true 6000
    return .ok nextBridge.toJson
  | "__orb_poll_events" =>
    let tokFilter? : Option (Array Nat) := (args.fieldArr? "tokens").map (fun xs => xs.filterMap (·.asNat?))
    let evs ← stRef.modifyGet fun s =>
      match tokFilter? with
      | none =>
        let items := s.queuedChannelEvents.map fun (tok, seq, payload) =>
          JVal.obj #[("token", JVal.nat tok), ("seq", JVal.nat seq), ("payload", payload)]
        (JVal.arr items, { s with queuedChannelEvents := #[] })
      | some wanted =>
        let (matched, remaining) := s.queuedChannelEvents.partition (fun (tok, _, _) => wanted.contains tok)
        let items := matched.map fun (tok, seq, payload) =>
          JVal.obj #[("token", JVal.nat tok), ("seq", JVal.nat seq), ("payload", payload)]
        (JVal.arr items, { s with queuedChannelEvents := remaining })
    return .ok evs
  | "desktop_connection_load" =>
    match connectionFilePath? st with
    | none => return .ok (webviewConnection st.connectionJson)
    | some path =>
      if !(← path.pathExists) then
        return .ok (webviewConnection st.connectionJson)
      try
        let raw ← IO.FS.readFile path
        match OrbBin.Json.parse raw.trimAscii.toString with
        | .ok jv =>
          noteConnection stRef jv
          return .ok (webviewConnection jv)
        | .error _ => return .error "Invalid saved connection"
      catch _ =>
        return .error "Cannot read saved connection"
  | "desktop_connection_save" =>
    let path? := connectionFilePath? st
    let logout ← IO.mkRef (none : Option (String × String × String))
    let res ← withUiPrefsLock path? do
      let rawConn := (args.field? "connection").getD args
      let target := if rawConn == .null then args.field? "expected" else some rawConn
      let some target := target | return .ok .null
      let target := canonicalDesktopConnection target
      let url := (target.fieldStr? "api_url").getD ""
      let some token := target.fieldStr? "token" | return .ok .null
      if url.isEmpty || token.isEmpty then return .ok .null
      let mut current := (← stRef.get).connectionJson
      let fileThere ← match path? with
        | some path => path.pathExists
        | none => pure false
      if path?.isSome && !fileThere && rawConn == .null then return .ok .null
      if let some path := path? then
        if fileThere then
          match OrbBin.Json.parse (← IO.FS.readFile path) with
          | .ok saved => current := saved
          | .error _ =>
            if rawConn == .null then return .error "Invalid saved connection"
      let saved := canonicalDesktopConnection current
      let sameSession := (saved.fieldStr? "api_url").map normalizeEndpointKey == some (normalizeEndpointKey url) &&
        saved.fieldStr? "token" == some token
      let mut next := target
      if rawConn == .null then
        -- Sign-out or expiry: only the matching account, and never `null` over the endpoint.
        if !sameSession then return .ok .null
        if let some rt := saved.fieldStr? "refresh_token" then logout.set (some (url, token, rt))
        next := signedOutConnection saved
      else if sameSession then
        -- Re-saving the same session keeps the refresh credential and username it already has.
        for f in ["username", "refresh_token"] do
          if next.fieldStr? f == none then
            if let some v := saved.fieldStr? f then next := next.setField f (.str v)
      if let some path := path? then
        if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 path (renderCompact next ++ "\n").toUTF8 then
          return .error e
      noteConnection stRef next
      return .ok .null
    -- Explicit sign-out also ends the session on Core, best effort and off the lock.
    if let some (url, token, rt) ← logout.get then
      let cur ← stRef.get
      discard <| IO.asTask (postCoreJson cur url token "/api/auth/logout" (.obj #[("refresh_token", .str rt)]))
    return res
  | "desktop_session_refresh" =>
    let apiUrl := ((args.fieldStr? "api_url").orElse (fun _ => args.fieldStr? "apiUrl")).getD ""
    let token := (args.fieldStr? "token").getD ""
    refreshDesktopSession stRef apiUrl token (fun path body => do postCoreJson (← stRef.get) apiUrl token path body)
  | "desktop_prefs_load" =>
    let sinceRev? := args.fieldStr? "since_rev"
    uiPrefsMutex.atomically do
      match ← readUiPrefsFromDisk (uiPrefsFilePath? st) with
      | .error e => return .error e
      | .ok (prefsObj, rev, existed) =>
        if existed && sinceRev? == some rev then
          return .ok (.obj #[("unchanged", .bool true), ("rev", .str rev), ("exists", .bool true)])
        return .ok (.obj #[("unchanged", .bool false), ("rev", .str rev), ("exists", .bool existed), ("prefs", prefsObj)])
  | "desktop_prefs_patch" =>
    let setKvs := ((args.field? "set").bind (·.asObj?)).getD #[]
    let removeKeys := ((args.fieldArr? "remove").getD #[]).filterMap (·.asStr?)
    let clearAll := (args.fieldBool? "clear").getD false
    let path? := uiPrefsFilePath? st
    withUiPrefsLock path? do
      let curObj ←
        if clearAll then pure (JVal.obj #[])
        else
          match ← readUiPrefsFromDisk path? with
          | .ok (obj, _, _) => pure obj
          | .error e => return .error e
      let curKvs := (curObj.asObj?).getD #[]
      let afterRem := curKvs.filter (fun (k, _) => !removeKeys.contains k)
      let merged := afterRem ++ setKvs
      let (nextObj, rev) := canonicalUiPrefs merged
      if let some path := path? then
        let payload := (renderCompact nextObj ++ "\n").toUTF8
        if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 path payload then
          return .error e
      return .ok (.obj #[("rev", .str rev), ("prefs", nextObj)])
  | "ui_cache_get" =>
    let kind := (args.fieldStr? "kind").getD ""
    let key := (args.fieldStr? "key").getD ""
    if !isValidUiCacheKind kind || key.isEmpty || key.utf8ByteSize > 512 then
      return .error "Invalid ui_cache_get arguments"
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
        | .ok db =>
          let sql :=
            if kind == "sidebar" then
              "SELECT payload_json FROM ui_sidebar WHERE scope_key = ?1;"
            else
              "SELECT payload_json FROM ui_transcript_raw WHERE record_key = ?1;"
          if let .ok rows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle sql #[key] then
            if rows.size ≥ 2 && rows[1]!.size ≥ 1 then
              return .ok (.str rows[1]![0]!)
          if kind == "transcript" then
            if let .ok mrows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "SELECT scope_key, mission_id, saved_at, head_json FROM ui_transcript_meta WHERE record_key = ?1;" #[key] then
              if mrows.size ≥ 2 && mrows[1]!.size ≥ 4 then
                let scopeKey := mrows[1]![0]!
                let missionId := mrows[1]![1]!
                let savedAt := mrows[1]![2]!.trimAscii.toString.toNat?.getD 0
                let headRaw := mrows[1]![3]!
                if let .ok headJv := OrbBin.Json.parse headRaw then
                  if let .ok erows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                      "SELECT event_json FROM ui_transcript_events WHERE record_key = ?1 ORDER BY idx ASC;" #[key] then
                    let mut streamArr : Array JVal := #[]
                    for rIdx in [1:erows.size] do
                      if erows[rIdx]!.size ≥ 1 then
                        if let .ok ej := OrbBin.Json.parse erows[rIdx]![0]! then
                          streamArr := streamArr.push ej
                    let baseFields := ((headJv.asObj?).getD #[]).filter (fun (fk, _) => fk != "stream" && fk != "items")
                    let snapJv := JVal.obj (baseFields ++ #[("items", .arr #[]), ("stream", .arr streamArr)])
                    let recJv := JVal.obj #[
                      ("id", .str key),
                      ("scope", .str scopeKey),
                      ("missionId", .str missionId),
                      ("savedAt", .nat savedAt),
                      ("snapshot", snapJv)
                    ]
                    return .ok (.str (renderCompact recJv))
        | .error _ => pure ()
        -- Legacy flat-file fallback (`~/.orb/ui-cache/*.cache`)
        match uiCacheDirPath? st with
        | none => return .ok .null
        | some dir =>
          let dirSt ← OrbBin.PosixExt.statPath dir.toString
          if !dirSt.exists_ then return .ok .null
          if dirSt.isSymlink then return .error "UI cache directory must not be a symlink"
          let path := uiCacheEntryPath dir kind key
          let fileSt ← OrbBin.PosixExt.statPath path.toString
          if !fileSt.exists_ || fileSt.isSymlink || !fileSt.isReg then return .ok .null
          try
            let raw ← IO.FS.readFile path
            let keyHex := LeanSys.Auth.bytesToHexLower key.toUTF8
            match parseUiCacheFile? raw keyHex with
            | some (_, payload) => return .ok (.str payload)
            | none => return .ok .null
          catch _ =>
            return .ok .null
    | _, _ => return .ok .null
  | "ui_cache_put" =>
    let kind := (args.fieldStr? "kind").getD ""
    let key := (args.fieldStr? "key").getD ""
    let rawJson := (args.fieldStr? "raw").getD ""
    let savedAt := (args.fieldNat? "saved_at").getD 0
    let tier := match args.fieldStr? "tier" with
      | some "warm" => "warm"
      | _ => if rawJson == "{}" then "warm" else "hot"
    if !isValidUiCacheKind kind || key.isEmpty || key.utf8ByteSize > 512 then
      return .error "Invalid ui_cache_put key"
    if rawJson.isEmpty || rawJson.utf8ByteSize > maxUiCacheRawBytes then
      return .error "Invalid ui_cache_put payload"
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
        | .ok db =>
          if kind == "sidebar" then
            match ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "INSERT INTO ui_sidebar (scope_key, saved_at, payload_json) VALUES (?1, ?2, ?3) ON CONFLICT(scope_key) DO UPDATE SET saved_at = excluded.saved_at, payload_json = excluded.payload_json WHERE excluded.saved_at >= ui_sidebar.saved_at;"
                #[key, s!"{savedAt}", rawJson] with
            | .ok _ =>
              let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "DELETE FROM ui_sidebar WHERE scope_key NOT IN (SELECT scope_key FROM ui_sidebar ORDER BY saved_at DESC, scope_key DESC LIMIT ?1);"
                #[s!"{maxUiSidebarScopes}"]
              return .ok .null
            | .error e => return .error e
          else
            if let .ok erows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "SELECT saved_at FROM ui_transcript_raw WHERE record_key = ?1;" #[key] then
              if erows.size ≥ 2 && erows[1]!.size ≥ 1 then
                let curTs := erows[1]![0]!.trimAscii.toString.toNat?.getD 0
                if curTs > savedAt then
                  return .ok .null
            if let .ok mrows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "SELECT saved_at FROM ui_transcript_meta WHERE record_key = ?1;" #[key] then
              if mrows.size ≥ 2 && mrows[1]!.size ≥ 1 then
                let curTs := mrows[1]![0]!.trimAscii.toString.toNat?.getD 0
                if curTs > savedAt then
                  return .ok .null
            -- Tombstone `{}` or raw transcript write also drops any shadowed sliced rows for `key`.
            let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle "DELETE FROM ui_transcript_events WHERE record_key = ?1;" #[key]
            let _ ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle "DELETE FROM ui_transcript_meta WHERE record_key = ?1;" #[key]
            match ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                "INSERT INTO ui_transcript_raw (record_key, saved_at, tier, payload_json) VALUES (?1, ?2, ?3, ?4) ON CONFLICT(record_key) DO UPDATE SET saved_at = excluded.saved_at, tier = excluded.tier, payload_json = excluded.payload_json WHERE excluded.saved_at >= ui_transcript_raw.saved_at;"
                #[key, s!"{savedAt}", tier, rawJson] with
            | .ok _ =>
              let demoteKeys ← reconcileSqliteTranscripts db.handle
              if !demoteKeys.isEmpty then
                return .ok (.obj #[("demote_keys", .arr (demoteKeys.map .str))])
              return .ok .null
            | .error e => return .error e
        | .error _ =>
          match uiCacheDirPath? st with
          | none => return .ok .null
          | some dir =>
            try
              IO.FS.createDirAll dir
              discard <| OrbBin.PosixExt.chmod dir.toString 0o700
            catch _ => pure ()
            let dirSt ← OrbBin.PosixExt.statPath dir.toString
            if dirSt.isSymlink then return .error "UI cache directory must not be a symlink"
            let path := uiCacheEntryPath dir kind key
            let (existingTs, _, _) ← readUiCacheMeta path
            if existingTs > savedAt then
              return .ok .null
            let keyHex := LeanSys.Auth.bytesToHexLower key.toUTF8
            let headerTs := if kind == "transcript" then s!"{savedAt}:{tier}" else s!"{savedAt}"
            let wire := (s!"{headerTs}\n{keyHex}\n" ++ rawJson).toUTF8
            if let .error e ← OrbBin.PosixExt.writeAtomicPrivate0600 path wire then
              return .error e
            if kind == "transcript" then
              let demoteKeys ← reconcileUiCacheTranscripts dir
              if !demoteKeys.isEmpty then
                return .ok (.obj #[("demote_keys", .arr (demoteKeys.map .str))])
            return .ok .null
    | _, _ => return .ok .null
  | "ui_cache_put_transcript" =>
    let scopeKey := (args.fieldStr? "scope").getD ""
    let missionId := (args.fieldStr? "mission_id").getD ""
    let savedAt := (args.fieldNat? "saved_at").getD 0
    let headRaw := (args.fieldStr? "head_raw").getD "{}"
    let eventsRaw := ((args.fieldArr? "events_raw").getD #[]).filterMap (·.asStr?)
    let startIdx := (args.fieldNat? "start_idx").getD 0
    let recordKey := s!"{scopeKey}::m:{missionId}"
    if scopeKey.isEmpty || missionId.isEmpty || recordKey.utf8ByteSize > 512 then
      return .error "Invalid ui_cache_put_transcript key"
    let mut totalBytes := headRaw.utf8ByteSize
    for ev in eventsRaw do
      totalBytes := totalBytes + ev.utf8ByteSize
    if totalBytes > maxUiCacheRawBytes then
      return .error "UI cache transcript exceeds 8 MiB limit"
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        let db ← match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
          | .ok d => pure d
          | .error e => return .error e
        if let .error e ← OrbBin.Sqlite.sqliteExecRaw db.handle "BEGIN IMMEDIATE;" then
          return .error e
        let stamps ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
            ("SELECT saved_at FROM ui_transcript_meta WHERE record_key = ?1 UNION ALL " ++
             "SELECT saved_at FROM ui_transcript_raw WHERE record_key = ?1;") #[recordKey]
        match stamps with
        | .error e =>
          let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle "ROLLBACK;"
          return .error e
        | .ok rows =>
          for row in rows.extract 1 rows.size do
            if (row[0]?.getD "").trimAscii.toString.toNat?.getD 0 > savedAt then
              let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle "ROLLBACK;"
              return .ok .null
        let txRes ← replaceTranscriptSlice db.handle recordKey scopeKey missionId headRaw savedAt startIdx eventsRaw
        match txRes with
        | .error e =>
          let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle "ROLLBACK;"
          return .error e
        | .ok () =>
          if let .error e ← OrbBin.Sqlite.sqliteExecRaw db.handle "COMMIT;" then
            let _ ← OrbBin.Sqlite.sqliteExecRaw db.handle "ROLLBACK;"
            return .error e
          let _ ← reconcileSqliteTranscripts db.handle
          return .ok .null
    | _, _ => return .ok .null
  | "ui_cache_get_tail" =>
    let scopeKey := (args.fieldStr? "scope").getD ""
    let missionId := (args.fieldStr? "mission_id").getD ""
    let tailLimit := max 1 (min ((args.fieldNat? "tail_limit").getD 80) 2000)
    let recordKey := s!"{scopeKey}::m:{missionId}"
    if scopeKey.isEmpty || missionId.isEmpty || recordKey.utf8ByteSize > 512 then
      return .error "Invalid ui_cache_get_tail arguments"
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
        | .error _ => return .ok .null
        | .ok db =>
          if let .ok mrows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
              "SELECT saved_at, total_events, head_json FROM ui_transcript_meta WHERE record_key = ?1;" #[recordKey] then
            if mrows.size ≥ 2 && mrows[1]!.size ≥ 3 then
              let savedAt := mrows[1]![0]!.trimAscii.toString.toNat?.getD 0
              let totalEvents := mrows[1]![1]!.trimAscii.toString.toNat?.getD 0
              let headRaw := mrows[1]![2]!
              let startIdx := if totalEvents > tailLimit then totalEvents - tailLimit else 0
              if let .ok erows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                  "SELECT idx, event_json FROM ui_transcript_events WHERE record_key = ?1 AND idx >= ?2 ORDER BY idx ASC;"
                  #[recordKey, s!"{startIdx}"] then
                let mut evArr : Array JVal := #[]
                let mut actualStart := startIdx
                if erows.size ≥ 2 && erows[1]!.size ≥ 1 then
                  actualStart := erows[1]![0]!.trimAscii.toString.toNat?.getD startIdx
                for rIdx in [1:erows.size] do
                  if erows[rIdx]!.size ≥ 2 then
                    evArr := evArr.push (.str erows[rIdx]![1]!)
                let mut spineArr : Array JVal := #[]
                if actualStart > 0 then
                  if let .ok srows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
                      ("SELECT event_json FROM ui_transcript_events WHERE record_key = ?1 AND idx < ?2 " ++
                       "AND (instr(event_json, '\"user_message\"') > 0 OR instr(event_json, '\"assistant_message\"') > 0) " ++
                       "ORDER BY idx ASC;")
                      #[recordKey, s!"{actualStart}"] then
                    for sIdx in [1:srows.size] do
                      if srows[sIdx]!.size ≥ 1 then
                        spineArr := spineArr.push (.str srows[sIdx]![0]!)
                return .ok (.obj #[
                  ("saved_at", .nat savedAt),
                  ("total_events", .nat totalEvents),
                  ("start_idx", .nat actualStart),
                  ("head_raw", .str headRaw),
                  ("events_raw", .arr evArr),
                  ("spine_raw", .arr spineArr)
                ])
          -- Fallback to whole raw transcript row if stored via legacy `ui_cache_put`
          if let .ok rrows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
              "SELECT payload_json FROM ui_transcript_raw WHERE record_key = ?1;" #[recordKey] then
            if rrows.size ≥ 2 && rrows[1]!.size ≥ 1 then
              return .ok (.obj #[("legacy_raw", .str rrows[1]![0]!)])
          return .ok .null
    | _, _ => return .ok .null
  | "ui_cache_get_slice" =>
    let scopeKey := (args.fieldStr? "scope").getD ""
    let missionId := (args.fieldStr? "mission_id").getD ""
    let beforeIdx := (args.fieldNat? "before_idx").getD 0
    let limit := max 1 (min ((args.fieldNat? "limit").getD 80) 2000)
    let recordKey := s!"{scopeKey}::m:{missionId}"
    if scopeKey.isEmpty || missionId.isEmpty || recordKey.utf8ByteSize > 512 then
      return .error "Invalid ui_cache_get_slice arguments"
    if beforeIdx == 0 then
      return .ok (.obj #[("start_idx", .nat 0), ("events_raw", .arr #[])])
    let startIdx := if beforeIdx > limit then beforeIdx - limit else 0
    match resolveOrbStateDir st, uiCacheSqlitePath? st with
    | some stateDir, some dbPath =>
      uiCacheMutex.atomically do
        match ← ensurePrivateSqliteHandle uiCacheDbPoolRef stateDir dbPath uiCacheSchemaSql with
        | .error _ => return .ok .null
        | .ok db =>
          if let .ok erows ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
              "SELECT idx, event_json FROM ui_transcript_events WHERE record_key = ?1 AND idx >= ?2 AND idx < ?3 ORDER BY idx ASC;"
              #[recordKey, s!"{startIdx}", s!"{beforeIdx}"] then
            let mut evArr : Array JVal := #[]
            let mut actualStart := startIdx
            if erows.size ≥ 2 && erows[1]!.size ≥ 1 then
              actualStart := erows[1]![0]!.trimAscii.toString.toNat?.getD startIdx
            for rIdx in [1:erows.size] do
              if erows[rIdx]!.size ≥ 2 then
                evArr := evArr.push (.str erows[rIdx]![1]!)
            return .ok (.obj #[
              ("start_idx", .nat actualStart),
              ("events_raw", .arr evArr)
            ])
          return .ok .null
    | _, _ => return .ok .null
  | "ui_cache_clear" =>
    stRef.modify fun s => { s with nativeChrome := {} }
    uiCacheMutex.atomically do
      if let some stateDir := resolveOrbStateDir st then
        if let some dbPath := uiCacheSqlitePath? st then
          let dbPathStr := dbPath.toString
          let pool ← uiCacheDbPoolRef.get
          for (p, db) in pool do
            if p == dbPathStr then
              OrbBin.Sqlite.sqliteCloseRaw db.handle
          uiCacheDbPoolRef.modify (fun xs => xs.filter (fun (p, _) => p != dbPathStr))
          for suf in #["", "-wal", "-shm"] do
            let target := dbPathStr ++ suf
            let fst ← OrbBin.PosixExt.statPath target
            if fst.exists_ && !fst.isSymlink && fst.isReg then
              try IO.FS.removeFile target catch _ => pure ()
          let _ := stateDir
      if let some dir := uiCacheDirPath? st then
        let dirSt ← OrbBin.PosixExt.statPath dir.toString
        if dirSt.exists_ && !dirSt.isSymlink then
          let entries ← try dir.readDir catch _ => pure #[]
          for e in entries do
            if (e.fileName.startsWith "sidebar-" || e.fileName.startsWith "transcript-") &&
               e.fileName.endsWith ".cache" then
              try IO.FS.removeFile e.path catch _ => pure ()
      return .ok .null
  | "ui_draft_get" =>
    let key := (args.fieldStr? "key").getD ""
    if key.isEmpty || key.utf8ByteSize > 1024 then
      return .error "Invalid ui_draft_get key"
    match resolveOrbStateDir st, uiDraftsSqlitePath? st with
    | some stateDir, some dbPath =>
      uiDraftsMutex.atomically do
        match ← ensurePrivateSqliteHandle uiDraftsDbPoolRef stateDir dbPath uiDraftsSchemaSql with
        | .error e => return .error e
        | .ok db =>
          match ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
              "SELECT value_json FROM ui_drafts WHERE scope_key = ?1;" #[key] with
          | .error e => return .error e
          | .ok rows =>
            if rows.size ≥ 2 && rows[1]!.size ≥ 1 then
              return .ok (.str rows[1]![0]!)
            return .ok .null
    | _, _ => return .ok .null
  | "ui_draft_put" =>
    let key := (args.fieldStr? "key").getD ""
    let rawVal := (args.fieldStr? "raw").getD ""
    let updatedAt := (args.fieldNat? "updated_at").getD 0
    let ifAbsent := args.fieldBool? "if_absent" == some true
    if key.isEmpty || key.utf8ByteSize > 1024 then
      return .error "Invalid ui_draft_put key"
    if rawVal.isEmpty || rawVal.utf8ByteSize > maxUiDraftRawBytes then
      return .error "Invalid ui_draft_put payload"
    match resolveOrbStateDir st, uiDraftsSqlitePath? st with
    | some stateDir, some dbPath =>
      uiDraftsMutex.atomically do
        let db ← match ← ensurePrivateSqliteHandle uiDraftsDbPoolRef stateDir dbPath uiDraftsSchemaSql with
          | .ok d => pure d
          | .error e => return .error e
        let sql :=
          if ifAbsent then
            "INSERT INTO ui_drafts (scope_key, updated_at, value_json) VALUES (?1, ?2, ?3) ON CONFLICT(scope_key) DO NOTHING;"
          else
            "INSERT INTO ui_drafts (scope_key, updated_at, value_json) VALUES (?1, ?2, ?3) ON CONFLICT(scope_key) DO UPDATE SET updated_at = excluded.updated_at, value_json = excluded.value_json WHERE excluded.updated_at >= ui_drafts.updated_at;"
        match ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle sql #[key, s!"{updatedAt}", rawVal] with
        | .ok _ =>
          evictExcessSqliteDrafts db.handle
          return .ok .null
        | .error e => return .error e
    | _, _ => return .ok .null
  | "ui_draft_delete" =>
    let key := (args.fieldStr? "key").getD ""
    if key.isEmpty || key.utf8ByteSize > 1024 then
      return .error "Invalid ui_draft_delete key"
    match resolveOrbStateDir st, uiDraftsSqlitePath? st with
    | some stateDir, some dbPath =>
      uiDraftsMutex.atomically do
        match ← ensurePrivateSqliteHandle uiDraftsDbPoolRef stateDir dbPath uiDraftsSchemaSql with
        | .error e => return .error e
        | .ok db =>
          match ← OrbBin.Sqlite.sqliteQueryRowsRaw db.handle
              "DELETE FROM ui_drafts WHERE scope_key = ?1;" #[key] with
          | .ok _ => return .ok .null
          | .error e => return .error e
    | _, _ => return .ok .null
  | "native_chrome_sync_state" =>
    match OrbLocald.NativeChrome.parseChromeSyncPayload args with
    | .error e => return .error e
    | .ok parsed =>
      let (applied, scopeSt) ← stRef.modifyGet fun s =>
        let (applied, scopeSt, nextHub) := s.nativeChrome.applyParsedSync parsed
        ((applied, scopeSt), { s with nativeChrome := nextHub })
      let rows := OrbLocald.NativeChrome.projectSidebarRows scopeSt
      if applied then
        stRef.modify fun s =>
          s.enqueueNamedEvent "native_chrome_rows_changed" (.obj #[
            ("scope", .str scopeSt.scope),
            ("revision", JVal.uint64 scopeSt.viewRevision),
            ("sync_revision", JVal.uint64 scopeSt.syncRevision),
            ("row_count", .nat rows.size)
          ])
        notifySseWakeups
      return .ok (.obj #[
        ("scope", .str scopeSt.scope),
        ("revision", JVal.uint64 scopeSt.viewRevision),
        ("sync_revision", JVal.uint64 scopeSt.syncRevision),
        ("applied", .bool applied),
        ("row_count", .nat rows.size)
      ])
  | "native_chrome_get_rows" =>
    let reqScope := (args.fieldStr? "scope").getD ""
    let filterQ := (args.fieldStr? "filter_query").getD ""
    let scopeSt ← resolveNativeChromeScope stRef reqScope
    let rows := OrbLocald.NativeChrome.projectSidebarRows scopeSt filterQ
    let footer := OrbLocald.NativeChrome.projectSidebarFooter scopeSt
    let inSettings :=
      scopeSt.onSettings || (OrbLocald.NativeChrome.settingsSectionIdForSelected scopeSt.selected).isSome
    return .ok (.obj #[
      ("scope", .str scopeSt.scope),
      ("revision", JVal.uint64 scopeSt.viewRevision),
      ("sync_revision", JVal.uint64 scopeSt.syncRevision),
      ("on_settings", .bool inSettings),
      ("selected", .str scopeSt.selected),
      ("footer", footer.toJson),
      ("rows", .arr (rows.map OrbLocald.NativeChrome.SidebarRow.toJson))
    ])
  | "native_chrome_toggle_expand" =>
    let reqScope := (args.fieldStr? "scope").getD ""
    let rowId := (args.fieldStr? "row_id").getD ""
    let explicitExp? := args.fieldBool? "expanded"
    let cleanRow := rowId.trimAscii.toString
    if cleanRow.isEmpty then
      return .error "Invalid native_chrome_toggle_expand row_id"
    let preScope ← resolveNativeChromeScope stRef reqScope
    let fallbackExp :=
      if explicitExp?.isSome || preScope.expandedIds.contains cleanRow || preScope.collapsedIds.contains cleanRow then
        false
      else
        ((OrbLocald.NativeChrome.projectSidebarRows preScope).find? (·.rowId == cleanRow)).map (·.expanded) |>.getD false
    let toggled? ← stRef.modifyGet fun s =>
      match s.nativeChrome.toggleExpand reqScope cleanRow explicitExp? (some fallbackExp) with
      | none => (none, s)
      | some (expandedNow, scopeSt, nextHub) =>
        (some (expandedNow, scopeSt), { s with nativeChrome := nextHub })
    match toggled? with
    | none => return .error "Unknown native chrome scope"
    | some (expandedNow, scopeSt) =>
      let rows := OrbLocald.NativeChrome.projectSidebarRows scopeSt
      let footer := OrbLocald.NativeChrome.projectSidebarFooter scopeSt
      stRef.modify fun s =>
        s.enqueueNamedEvent "native_chrome_rows_changed" (.obj #[
          ("scope", .str scopeSt.scope),
          ("revision", JVal.uint64 scopeSt.viewRevision),
          ("sync_revision", JVal.uint64 scopeSt.syncRevision),
          ("row_count", .nat rows.size)
        ])
      notifySseWakeups
      return .ok (.obj #[
        ("scope", .str scopeSt.scope),
        ("revision", JVal.uint64 scopeSt.viewRevision),
        ("sync_revision", JVal.uint64 scopeSt.syncRevision),
        ("row_id", .str cleanRow),
        ("expanded", .bool expandedNow),
        ("footer", footer.toJson),
        ("rows", .arr (rows.map OrbLocald.NativeChrome.SidebarRow.toJson))
      ])
  | "native_chrome_move_admit" =>
    let itemKind := (args.fieldStr? "item_kind").getD ""
    let srcProj := (args.fieldStr? "src_project").getD ""
    let srcPath := (args.fieldStr? "src_path").getD ""
    let dstProj := (args.fieldStr? "dst_project").getD ""
    let dstPath := (args.fieldStr? "dst_path").getD ""
    let admitted := OrbLocald.NativeChrome.admitSidebarMove itemKind srcProj srcPath dstProj dstPath
    return .ok (.obj #[("admitted", .bool admitted)])
  | "native_chrome_palette_query" =>
    let reqScope := (args.fieldStr? "scope").getD ""
    let query := (args.fieldStr? "query").getD ""
    let limit := (args.fieldNat? "limit").getD 24
    let scopeSt ← resolveNativeChromeScope stRef reqScope
    let items := OrbLocald.NativeChrome.queryPaletteItems scopeSt query limit
    return .ok (.obj #[
      ("scope", .str scopeSt.scope),
      ("query", .str query),
      ("items", .arr (items.map OrbLocald.NativeChrome.PaletteItem.toJson))
    ])
  | "diagnostics_append" =>
    let lines : Array String := match args.fieldArr? "lines" with
      | some xs => xs.filterMap (·.asStr?)
      | none => #[]
    appendDiagnosticsLines st lines
    return .ok .null
  | "reveal_logs" =>
    match logsDirPath? st with
    | none => return .error "Log folder unavailable"
    | some dir =>
      try IO.FS.createDirAll dir catch _ => pure ()
      match ← runDetachedOpenDirectory st.hostOs dir.toString with
      | .ok () => return .ok .null
      | .error e => return .error s!"Could not open the log folder: {e}"
  | "open_url" =>
    let url := (args.fieldStr? "url").getD ""
    if !isSafeHttpUrl url then
      return .error "Refusing unsafe or non-HTTP URL"
    match ← runDetachedOpen st.hostOs #[url.trimAscii.toString] with
    | .ok () => return .ok .null
    | .error e => return .error s!"Could not open URL: {e}"
  | "reveal_download" =>
    let name := (args.fieldStr? "name").getD ""
    if !isSafeBasename name || st.homeDir.trimAscii.toString.isEmpty then
      return .error "Could not reveal download"
    let dlDir := System.FilePath.mk st.homeDir.trimAscii.toString / "Downloads"
    let dlPath := dlDir / name.trimAscii.toString
    if (← dlPath.pathExists) then
      match ← runDetachedRevealFile st.hostOs dlPath.toString dlDir.toString with
      | .ok () => return .ok .null
      | .error e => return .error s!"Could not reveal download: {e}"
    else if (← dlDir.pathExists) then
      match ← runDetachedOpenDirectory st.hostOs dlDir.toString with
      | .ok () => return .ok .null
      | .error e => return .error s!"Could not open Downloads folder: {e}"
    else
      return .error "Download file not found"
  | "set_window_theme" =>
    return .ok .null
  | "local_machine_metrics" =>
    let details := (args.fieldBool? "details").getD false
    let snap ← sampleHostMetricsCached stRef details
    return .ok snap
  | "paloma_ssh_pubkey" =>
    if st.homeDir.trimAscii.toString.isEmpty then return .ok .null
    let pubPath := System.FilePath.mk st.homeDir.trimAscii.toString / ".ssh" / "paloma.pub"
    if !(← pubPath.pathExists) then return .ok .null
    try
      let txt := (← IO.FS.readFile pubPath).trimAscii.toString
      return .ok (if txt.isEmpty then .null else .str txt)
    catch _ =>
      return .ok .null
  | "pending_requests_list" => pendingRequests stRef false args pendingIO?
  | "pending_requests_approve" => pendingRequests stRef true args pendingIO?
  | "pending_decide" | "pending_decision_answer" => pendingDecisionAnswer stRef args pendingIO?
  | "decision_mode" => pendingDecisionMode stRef (args.field? "decisionAutoMode").isSome args pendingIO?
  | "decision_mode_get" => pendingDecisionMode stRef false args pendingIO?
  | "decision_mode_set" => pendingDecisionMode stRef true args pendingIO?
  | "approval_key_status" =>
    match st.signerBin? with
    | some bin =>
      if (st.hostOs == "macos" || st.hostOs == "linux") && (← System.FilePath.pathExists bin) then
        match ← runOrbSigner bin (resolveApprovalKeyArgs st "public") with
        | .ok jv =>
          let pk := (jv.fieldStr? "public_key").getD ""
          return .ok (.obj #[("available", .bool true), ("enrolled", .bool (!pk.isEmpty)), ("public_key", if pk.isEmpty then .null else .str pk)])
        | .error (3, _) =>
          return .ok (.obj #[("available", .bool false), ("enrolled", .bool false), ("public_key", .null)])
        | .error _ =>
          if st.hostOs == "linux" then
            match ← runOrbSigner bin #["status"] none with
            | .ok sjv =>
              let avail := (sjv.fieldStr? "available") == some "true" || (sjv.fieldBool? "available") == some true
              return .ok (.obj #[("available", .bool avail), ("enrolled", .bool false), ("public_key", .null)])
            | .error _ =>
              return .ok (.obj #[("available", .bool false), ("enrolled", .bool false), ("public_key", .null)])
          else
            return .ok (.obj #[("available", .bool true), ("enrolled", .bool false), ("public_key", .null)])
      else
        return .ok (.obj #[("available", .bool false), ("enrolled", .bool false), ("public_key", .null)])
    | none =>
      return .ok (.obj #[("available", .bool false), ("enrolled", .bool false), ("public_key", .null)])
  | "approval_key_create" =>
    match st.signerBin? with
    | some bin =>
      if st.hostOs == "macos" || st.hostOs == "linux" then
        resetSignerServer
        stRef.modify fun s => { s with approvalGraceUntil := 0 }
        match ← runOrbSigner bin (resolveApprovalKeyArgs st "create") with
        | .ok jv =>
          let pk := (jv.fieldStr? "public_key").getD ""
          if pk.isEmpty then return .error "orb-signer returned empty public_key"
          return .ok (.str pk)
        | .error (_, msg) => return .error msg
      else return .error "Approval key signing is unavailable on this host"
    | none => return .error "Approval key signing is unavailable on this host"
  | "approval_sign" =>
    let payload := (args.fieldStr? "payload").getD ""
    match st.signerBin? with
    | some bin =>
      if st.hostOs == "macos" || st.hostOs == "linux" then
        match ← signViaOrbSignerServer bin (resolveApprovalKeyPath st) st.approvalGraceSecs payload with
        | .ok jv =>
          let sig := (jv.fieldStr? "signature").getD ""
          if sig.isEmpty then return .error "orb-signer returned empty signature"
          let graceNat :=
            if st.approvalGraceSecs > 0 then
              (jv.fieldStr? "grace_until").bind String.toNat? |>.getD 0
            else 0
          stRef.modify fun s => { s with approvalGraceUntil := graceNat.toUInt64 }
          return .ok (.str sig)
        | .error (2, _) =>
          stRef.modify fun s => { s with approvalGraceUntil := 0 }
          return .error "cancelled"
        | .error (_, msg) =>
          stRef.modify fun s => { s with approvalGraceUntil := 0 }
          return .error msg
      else return .error "Approval key signing unavailable on this host"
    | none => return .error "Approval key signing unavailable on this host"
  | "approval_grace_until" =>
    let nowSec ← OrbBin.PosixExt.nowEpoch
    let rem : Nat := if st.approvalGraceUntil > nowSec then st.approvalGraceUntil.toNat else 0
    return .ok (JVal.nat rem)
  | "set_approval_grace" =>
    let secs := ((args.fieldNat? "secs").orElse (fun _ => args.fieldNat? "seconds")).getD 300
    let clamped := min secs 3600
    let changed ← stRef.modifyGet fun s =>
      let diff := s.approvalGraceSecs != clamped
      (diff, { s with
          approvalGraceSecs := clamped,
          approvalGraceUntil := if diff || clamped == 0 then 0 else s.approvalGraceUntil })
    if changed then
      resetSignerServer
    return .ok .null
  | "biometric_status" =>
    if st.hostOs != "macos" && (st.hostOs != "linux" || st.signerBin?.isNone) then
      return .ok (.obj #[
        ("available", .bool false),
        ("kind", .str "none"),
        ("label", .str ""),
        ("biometry_type", .str "none")
      ])
    match st.signerBin? with
    | some bin =>
      if (← System.FilePath.pathExists bin) then
        match ← runOrbSigner bin #["status"] none with
        | .ok jv =>
          let avail := (jv.fieldStr? "available") == some "true" || (jv.fieldBool? "available") == some true
          let kind := (jv.fieldStr? "kind").getD (if avail then "touch_id" else "none")
          let label := (jv.fieldStr? "label").getD (if avail then "Touch ID" else "")
          return .ok (.obj #[
            ("available", .bool avail),
            ("kind", .str kind),
            ("label", .str label),
            ("biometry_type", .str kind)
          ])
        | .error _ =>
          let fallbackAvail := st.hostOs == "macos"
          return .ok (.obj #[
            ("available", .bool fallbackAvail),
            ("kind", .str (if fallbackAvail then "touch_id" else "none")),
            ("label", .str (if fallbackAvail then "Touch ID" else "")),
            ("biometry_type", .str (if fallbackAvail then "touch_id" else "none"))
          ])
      else
        return .ok (.obj #[
          ("available", .bool false),
          ("kind", .str "none"),
          ("label", .str ""),
          ("biometry_type", .str "none")
        ])
    | none =>
      return .ok (.obj #[
        ("available", .bool true),
        ("kind", .str "touch_id"),
        ("label", .str "Touch ID"),
        ("biometry_type", .str "touch_id")
      ])
  | "biometric_authenticate" =>
    if st.hostOs != "macos" && st.hostOs != "linux" then
      return .error "Biometric authentication is unavailable on this host"
    match st.signerBin? with
    | none =>
      return .error "orb-signer binary not found"
    | some bin =>
      let rawReason := (args.fieldStr? "reason").getD "Authenticate"
      let cleanReason := if rawReason.trimAscii.toString.isEmpty then "Authenticate" else rawReason.trimAscii.toString
      match ← runOrbSigner bin #["auth", "--reason", cleanReason] none with
      | .ok jv =>
        let ok := (jv.fieldStr? "authenticated") == some "true" || (jv.fieldBool? "authenticated") == some true
        if ok then return .ok (.bool true)
        else return .error "biometric_failed"
      | .error (2, _) => return .error "biometric_cancelled"
      | .error (_, msg) => return .error msg
  | "client_link_active" =>
    if (args.fieldBool? "inspect").getD false then
      return .ok st.clientLink.toSummaryJson
    return .ok (.bool (st.clientLink.connected && !st.clientLink.unsupportedLatched))
  | "client_link_connect" =>
    let connObj := (args.field? "connection").getD args
    let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD st.bridge.configuredTarget
    let build? := (args.fieldStr? "server_build").orElse (fun _ =>
      (args.fieldStr? "serverBuild").orElse (fun _ => connObj.fieldStr? "server_build"))
    let obsStatusNat := ((args.fieldNat? "observed_http_status").orElse (fun _ => args.fieldNat? "httpStatus")).getD 0
    let obsStatus := UInt16.ofNat (min obsStatusNat 65535)
    let peerAck? := (args.fieldUInt64? "peer_ack_seq").orElse (fun _ => args.fieldUInt64? "peerAckSeq")
    let res : Except String JVal ← stRef.modifyGet fun s =>
      let stepped := s.clientLink.stepEndpointEpoch epRaw build? obsStatus
      if stepped.unsupportedLatched then
        (.ok (.bool false), { s with clientLink := stepped })
      else
        let connectedCl := { stepped with connected := true }
        match peerAck? with
        | none =>
          (.ok (.bool true), { s with clientLink := connectedCl })
        | some peerAck =>
          match connectedCl.resyncWindow peerAck with
          | .error e => (.error e, { s with clientLink := connectedCl })
          | .ok (floorSeq, replayFrames) =>
            let ackedCl := match connectedCl.ackUpTo floorSeq with
              | .ok c => c
              | .error _ => connectedCl
            let summary := (ackedCl.toSummaryJson.setField "replay_from_seq" (JVal.uint64 floorSeq)).setField
              "replay_frames" (.arr (replayFrames.map fun f => .obj #[
                ("seq", JVal.uint64 f.seq),
                ("mission", .str f.missionId),
                ("payload", f.payload)
              ]))
            if (args.fieldBool? "inspect").getD false then
              (.ok summary, { s with clientLink := ackedCl })
            else
              (.ok (.bool true), { s with clientLink := ackedCl })
    return res
  | "client_link_flush" =>
    let action? := (args.fieldStr? "action").map (·.trimAscii.toString.toLower)
    let missionId := ((args.fieldStr? "mission").orElse (fun _ => args.fieldStr? "id")).getD ""
    match action? with
    | some "enqueue" =>
      let payload := (args.field? "payload").getD (.obj #[])
      let maxCap? := args.fieldNat? "max_cap"
      let res : Except String JVal ← stRef.modifyGet fun s =>
        let cl0 := match maxCap? with
          | some cap =>
            let c16 := UInt16.ofNat (min cap 65535)
            if 1 ≤ c16 && c16 ≤ 256 then { s.clientLink with maxCap := c16 } else s.clientLink
          | none => s.clientLink
        match cl0.enqueueFrame missionId payload with
        | .error e => (.error e, { s with clientLink := cl0 })
        | .ok (frame, clNext) =>
          (.ok (.obj #[
            ("seq", JVal.uint64 frame.seq),
            ("unacked_count", JVal.nat clNext.unackedFrames.size),
            ("last_acked_seq", JVal.uint64 clNext.lastAckedSeq),
            ("head_seq", JVal.uint64 clNext.headSeq)
          ]), { s with clientLink := clNext })
      return res
    | some "ack" =>
      let ackSeq := ((args.fieldUInt64? "ack_seq").orElse (fun _ => args.fieldUInt64? "ackSeq")).getD 0
      let res : Except String JVal ← stRef.modifyGet fun s =>
        match s.clientLink.ackUpTo ackSeq with
        | .error e => (.error e, s)
        | .ok clNext => (.ok clNext.toSummaryJson, { s with clientLink := clNext })
      return res
    | some "resync" =>
      let peerAck := ((args.fieldUInt64? "peer_ack_seq").orElse (fun _ => args.fieldUInt64? "peerAckSeq")).getD st.clientLink.lastAckedSeq
      match st.clientLink.resyncWindow peerAck with
      | .error e => return .error e
      | .ok (floorSeq, replayFrames) =>
        return .ok (.obj #[
          ("replay_from_seq", JVal.uint64 floorSeq),
          ("head_seq", JVal.uint64 st.clientLink.headSeq),
          ("replay_count", JVal.nat replayFrames.size),
          ("frames", .arr (replayFrames.map fun f => .obj #[
            ("seq", JVal.uint64 f.seq),
            ("mission", .str f.missionId),
            ("payload", f.payload)
          ]))
        ])
    | _ =>
      let activeOk := st.clientLink.connected && !st.clientLink.unsupportedLatched
      let drained := activeOk && st.clientLink.hasCarriedMission missionId && !st.clientLink.hasPendingForMission missionId
      return .ok (.bool drained)
  | "client_link_set_capabilities" =>
    let connObj := (args.field? "connection").getD args
    let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD st.clientLink.endpoint
    let build? := (args.fieldStr? "server_build").orElse (fun _ => args.fieldStr? "serverBuild")
    let obsStatusNat := ((args.fieldNat? "observed_http_status").orElse (fun _ => args.fieldNat? "httpStatus")).getD 0
    let obsStatus := UInt16.ofNat (min obsStatusNat 65535)
    let harnesses := (args.field? "harnesses").getD st.clientLink.harnesses
    stRef.modify fun s =>
      let stepped := s.clientLink.stepEndpointEpoch epRaw build? obsStatus
      { s with clientLink := { stepped with harnesses := harnesses } }
    return .ok .null
  | "client_link_start_result" =>
    let reqId := ((args.fieldStr? "requestId").orElse (fun _ => args.fieldStr? "request_id")).getD ""
    let okFlag := (args.fieldBool? "ok").getD false
    let mid? := ((args.fieldStr? "missionId").orElse (fun _ => args.fieldStr? "mission_id")).filter (fun m => !m.isEmpty)
    let err? := (args.fieldStr? "error").filter (fun e => !e.isEmpty)
    if !reqId.trimAscii.toString.isEmpty then
      stRef.modify fun s =>
        let cleanReq := reqId.trimAscii.toString
        let kept := s.clientLink.startReceipts.filter (fun r => r.requestId != cleanReq)
        let nextRecs := kept.push { requestId := cleanReq, ok := okFlag, missionId := mid?, errorMsg := err? }
        { s with clientLink := { s.clientLink with startReceipts := nextRecs } }
    return .ok .null
  | "local_bindings_refresh" =>
    ensurePersistedBindingsLoaded stRef true
    let cur ← stRef.get
    return .ok cur.bindingsSnapshotJson
  | "local_binding_set" =>
    ensurePersistedBindingsLoaded stRef true
    let bid := (args.fieldStr? "id").getD ""
    let bval := (args.field? "binding").getD (.obj #[])
    let ifAbsent := (args.fieldBool? "ifAbsent").getD false
    let cwdCanon? ← match bval.fieldStr? "cwd" with
      | some c => canonicalizeExistingPath? c
      | none => pure none
    let (snap, didChange, prevEntry?, stAfter) ← stRef.modifyGet fun s =>
      if bid.isEmpty || (ifAbsent && (s.bindingsEntries.any (fun (k, _) => k == bid))) then
        ((s.bindingsSnapshotJson, false, none, s), s)
      else
        let prev? := (s.bindingsEntries.find? (fun (k, _) => k == bid)).map Prod.snd
        let filtered := s.bindingsEntries.filter (fun (k, _) => k != bid)
        -- `binding: null` forgets it (the conversation moved to another machine).
        let nextEntries := if bval.isNull then filtered else filtered.push (bid, bval)
        let nextRev := s.bindingsRevision + 1
        let nextSnap : JVal := .obj #[("revision", JVal.nat nextRev), ("bindings", .obj nextEntries)]
        let nextRoots := match cwdCanon? with
          | some rp => if rp != "/" && !s.grantedBrowseRoots.contains rp then s.grantedBrowseRoots.push rp else s.grantedBrowseRoots
          | none => s.grantedBrowseRoots
        let s1 := { s with bindingsRevision := nextRev, bindingsEntries := nextEntries, grantedBrowseRoots := nextRoots }
        let s2 := s1.publishChannelEvent "local_bindings" nextSnap
        ((nextSnap, true, prev?, s2), s2)
    if didChange then
      let isAgy := (bval.fieldStr? "harness").getD "" == "antigravity"
      let prevHadSid := prevEntry?.any (fun p => !((p.fieldStr? "sessionId").getD "").trimAscii.toString.isEmpty)
      let prevSrc := prevEntry?.bind (fun p => p.fieldStr? "accountSource") |>.getD ""
      let nextSrc := (bval.fieldStr? "accountSource").getD ""
      if !bval.isNull && isAgy && (bval.fieldStr? "sessionId").isNone && (prevHadSid || prevSrc != nextSrc) then
        if let some mgr := stAfter.warmMgr? then
          OrbBin.ClaudeControl.clearFinishedRunSessionId mgr bid
        OrbBin.ClaudeControl.clearPersistedRunSessionId ((resolveOrbStateDir stAfter).map (· / "local-runs")) bid
      persistBindingsSnapshot stAfter
    return .ok snap
  | "local_bindings_subscribe" =>
    ensurePersistedBindingsLoaded stRef
    let tok ← stRef.modifyGet fun s =>
      s.subscribe "local_bindings" (some s.bindingsSnapshotJson)
    return .ok (JVal.nat tok)
  | "local_interaction_subscribe" =>
    let rawId := ((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).getD ""
    let cleanId := rawId.trimAscii.toString
    let target? : Option String := if cleanId.isEmpty then none else some cleanId
    let tok ← stRef.modifyGet fun s =>
      let initEv := if cleanId.isEmpty then .null else s.activeInteractionJson cleanId
      s.subscribe "local_interaction" (some initEv) target?
    return .ok (JVal.nat tok)
  | "project_context_subscribe" =>
    let tok ← stRef.modifyGet fun s =>
      s.subscribe "project_context" none
    return .ok (JVal.nat tok)
  | "local_agents_subscribe" =>
    let rawId := ((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).getD ""
    let cleanId := rawId.trimAscii.toString
    let target? : Option String := if cleanId.isEmpty then none else some cleanId
    let mgr ← ensureWarmManager stRef
    let initEv? : Option JVal ←
      if cleanId.isEmpty then
        pure none
      else
        match ← OrbBin.ClaudeControl.getRunState? mgr cleanId with
        | none => return .error "no local run"
        | some rs =>
          pure (some (.obj #[
            ("text", .str rs.text),
            ("reset", .bool true),
            ("activities", .arr (rs.activities.map OrbBin.ClaudeControl.LocalActivityItem.toJVal)),
            ("state", if rs.done then rs.toPollJVal else .null)
          ]))
    let tok ← stRef.modifyGet fun s =>
      s.subscribe "local_agents" initEv? target?
    return .ok (JVal.nat tok)
  | "local_bindings_unsubscribe" | "local_interaction_unsubscribe"
  | "project_context_unsubscribe" | "local_agents_unsubscribe" =>
    let tok := (args.fieldNat? "token").getD 0
    stRef.modify fun s => s.unsubscribe tok
    return .ok .null
  | "offer_upload_folder" =>
    let batch := (args.fieldStr? "batch").getD ""
    if batch.trimAscii.toString.isEmpty then
      return .error "Missing upload batch token"
    let rawRoots := ((args.fieldArr? "roots").getD #[]).filterMap (·.asStr?)
    let mut canonRoots : Array String := #[]
    for r in rawRoots do
      if let some rp ← canonicalizeExistingPath? r then
        if rp != "/" && !canonRoots.contains rp then
          canonRoots := canonRoots.push rp
    if canonRoots.isEmpty then
      return .error "No valid folder root for upload offer"
    let rawFiles := (args.fieldArr? "files").getD #[]
    let mut allowedPairs : Array (String × String) := #[]
    for item in rawFiles do
      let explicitLocal? := (item.fieldStr? "local_path").orElse (fun _ => item.fieldStr? "localPath")
      let explicitRel? := (item.fieldStr? "relative_path").orElse (fun _ => item.fieldStr? "relativePath")
      let (rel, lp) :=
        match explicitLocal?, explicitRel? with
        | some l, some r => (r, l)
        | some l, none   => ((item.fieldStr? "path").getD "", l)
        | none, some r   => (r, (item.fieldStr? "path").getD "")
        | none, none     => ("", "")
      if !rel.isEmpty && !lp.isEmpty then
        let lst ← OrbBin.PosixExt.statPath lp
        if lst.exists_ && lst.isReg && !lst.isSymlink then
          if let some fpReal ← canonicalizeExistingPath? lp then
            if canonRoots.any (fun r => isCanonicalWithinRoot fpReal r) then
              allowedPairs := allowedPairs.push (rel, fpReal)
    let cleanBatch := batch.trimAscii.toString
    stRef.modify fun s =>
      let kept := s.offeredUploadBatches.filter (fun (b, _, _) => b != cleanBatch)
      { s with offeredUploadBatches := kept.push (cleanBatch, canonRoots, allowedPairs) }
    return .ok .null
  | "grant_upload_files" =>
    let rawPaths := ((args.fieldArr? "paths").getD #[]).filterMap (·.asStr?)
    let mut canonFiles : Array String := #[]
    for p in rawPaths do
      let lst ← OrbBin.PosixExt.statPath p
      if lst.exists_ && lst.isReg && !lst.isSymlink then
        if let some fpReal ← canonicalizeExistingPath? p then
          if !canonFiles.contains fpReal then
            canonFiles := canonFiles.push fpReal
    if !canonFiles.isEmpty then
      stRef.modify fun s =>
        let merged := canonFiles.foldl (fun acc f => if acc.contains f then acc else acc.push f) s.grantedUploadFiles
        { s with grantedUploadFiles := merged }
    return .ok .null
  | "grant_browse_root" =>
    let rawPath := (args.fieldStr? "path").getD ""
    let some rp ← canonicalizeExistingPath? rawPath
      | return .error "Directory does not exist"
    if rp == "/" then return .error "Refusing root filesystem for browse grant"
    let lst ← OrbBin.PosixExt.statPath rp
    if !lst.exists_ || !lst.isDir then return .error "Browse grant path is not a directory"
    stRef.modify fun s =>
      if s.grantedBrowseRoots.contains rp then s
      else { s with grantedBrowseRoots := s.grantedBrowseRoots.push rp }
    return .ok .null
  | "grant_upload_folder" =>
    let key := ((args.fieldStr? "batch").orElse (fun _ => args.fieldStr? "path")).getD ""
    let cleanKey := key.trimAscii.toString
    if cleanKey.isEmpty then return .ok .null
    let relFilter? : Option (Array String) :=
      (args.fieldArr? "relativePaths").orElse (fun _ => args.fieldArr? "relative_paths")
        |>.map (fun xs => xs.filterMap (·.asStr?))
    let curSt ← stRef.get
    if let some (_, roots, pairs) := curSt.offeredUploadBatches.find? (fun (b, _, _) => b == cleanKey) then
      let selectedFiles : Array String := pairs.filterMap fun (rel, fpReal) =>
        match relFilter? with
        | none => some fpReal
        | some wanted => if wanted.isEmpty || wanted.contains rel then some fpReal else none
      stRef.modify fun s =>
        let kept := s.grantedUploadBatches.filter (fun (b, _) => b != cleanKey)
        let mergedRoots := roots.foldl (fun acc r => if acc.contains r then acc else acc.push r) s.grantedBrowseRoots
        { s with
            grantedUploadBatches := kept.push (cleanKey, selectedFiles)
            grantedBrowseRoots := mergedRoots }
      return .ok .null
    else
      if let some rp ← canonicalizeExistingPath? cleanKey then
        if rp != "/" then
          let lst ← OrbBin.PosixExt.statPath rp
          if lst.exists_ && lst.isDir then
            stRef.modify fun s =>
              let gf := if s.grantedFolders.contains rp then s.grantedFolders else s.grantedFolders.push rp
              let gb := if s.grantedBrowseRoots.contains rp then s.grantedBrowseRoots else s.grantedBrowseRoots.push rp
              { s with grantedFolders := gf, grantedBrowseRoots := gb }
      return .ok .null
  | "revoke_upload_folder" =>
    let key := ((args.fieldStr? "batch").orElse (fun _ => args.fieldStr? "path")).getD ""
    let cleanKey := key.trimAscii.toString
    let canon? ← canonicalizeExistingPath? cleanKey
    stRef.modify fun s =>
      let matchLegacy (g : String) : Bool :=
        g == cleanKey || (match canon? with | some rp => g == rp | none => false)
      { s with
          offeredUploadBatches := s.offeredUploadBatches.filter (fun (b, _, _) => b != cleanKey)
          grantedUploadBatches := s.grantedUploadBatches.filter (fun (b, _) => b != cleanKey)
          grantedFolders := s.grantedFolders.filter (fun g => !matchLegacy g) }
    return .ok .null
  | "stat_upload_file" =>
    let p := (args.fieldStr? "path").getD ""
    let some canonFp ← checkCanonicalUploadRead st p
      | return .error "File was not granted for upload"
    try
      let m ← canonFp.metadata
      let modMs := m.modified.sec.toNat * 1000
      return .ok (.obj #[("size", JVal.nat m.byteSize.toNat), ("modified", JVal.nat modMs)])
    catch e =>
      return .error s!"Cannot stat upload file: {e}"
  | "read_upload_file" =>
    let p := (args.fieldStr? "path").getD ""
    let maxBytes := (args.fieldNat? "maxBytes").getD (20 * 1024 * 1024)
    let some canonFp ← checkCanonicalUploadRead st p
      | return .error "File was not granted for upload"
    try
      let m ← canonFp.metadata
      if m.byteSize.toNat > maxBytes then
        return .error s!"File exceeds maximum size ({maxBytes} bytes)"
      let raw ← IO.FS.readBinFile canonFp
      return .ok (.str (OrbBin.PosixExt.base64Encode raw))
    catch e =>
      return .error s!"Cannot read upload file: {e}"
  | "read_upload_file_chunk" =>
    let p := (args.fieldStr? "path").getD ""
    let offset := (args.fieldNat? "offset").getD 0
    let length := min ((args.fieldNat? "length").getD (4 * 1024 * 1024)) (8 * 1024 * 1024)
    let some canonFp ← checkCanonicalUploadRead st p
      | return .error "File was not granted for upload"
    try
      let h ← IO.FS.Handle.mk canonFp .read
      h.rewind
      let mut skipped : Nat := 0
      while skipped < offset do
        let step := min (offset - skipped) 1048576
        let chunk ← h.read step.toUSize
        if chunk.isEmpty then skipped := offset
        else skipped := skipped + chunk.size
      let data ← h.read length.toUSize
      return .ok (.str (OrbBin.PosixExt.base64Encode data))
    catch e =>
      return .error s!"Cannot read upload file chunk: {e}"
  | "stage_upload_file" =>
    let name := (args.fieldStr? "name").getD ""
    let b64 := ((args.fieldStr? "dataBase64").orElse (fun _ => args.fieldStr? "data_base64")).getD ""
    if !isSafeBasename name then
      return .error "Invalid upload filename"
    let some rawBytes := OrbBin.PosixExt.base64Decode? b64
      | return .error "Invalid base64 upload payload"
    let baseRoot : System.FilePath :=
      match resolveOrbStateDir st with
      | some d => d / "staged-uploads"
      | none => System.FilePath.mk "/tmp/orb-staged-uploads"
    let uid ← randomUuidV4
    let stageDir := baseRoot / uid
    try
      IO.FS.createDirAll stageDir
      let _ ← OrbBin.PosixExt.chmod stageDir.toString 0o700
      let destFp := stageDir / name.trimAscii.toString
      IO.FS.writeBinFile destFp rawBytes
      let _ ← OrbBin.PosixExt.chmod destFp.toString 0o600
      let canonPath := (← canonicalizeExistingPath? destFp.toString).getD destFp.toString
      let canonDir := (← canonicalizeExistingPath? stageDir.toString).getD stageDir.toString
      stRef.modify fun s =>
        let gf := if s.grantedUploadFiles.contains canonPath then s.grantedUploadFiles else s.grantedUploadFiles.push canonPath
        let gb := if s.grantedBrowseRoots.contains canonDir then s.grantedBrowseRoots else s.grantedBrowseRoots.push canonDir
        { s with grantedUploadFiles := gf, grantedBrowseRoots := gb }
      return .ok (.str canonPath)
    catch e =>
      return .error s!"Could not stage upload file: {e}"
  | "stage_upload_file_from_path" =>
    let srcRaw := (args.fieldStr? "path").getD ""
    let nameRaw := (args.fieldStr? "name").getD ""
    let some srcFp ← checkCanonicalUploadRead st srcRaw
      | return .error "File was not granted for upload"
    let fallbackName := srcFp.fileName.getD "attachment.bin"
    let safeName := if isSafeBasename nameRaw then nameRaw.trimAscii.toString else fallbackName
    if !isSafeBasename safeName then
      return .error "Invalid staged filename"
    let baseRoot : System.FilePath :=
      match resolveOrbStateDir st with
      | some d => d / "staged-uploads"
      | none => System.FilePath.mk "/tmp/orb-staged-uploads"
    let uid ← randomUuidV4
    let stageDir := baseRoot / uid
    try
      let rawBytes ← IO.FS.readBinFile srcFp
      IO.FS.createDirAll stageDir
      let _ ← OrbBin.PosixExt.chmod stageDir.toString 0o700
      let destFp := stageDir / safeName
      IO.FS.writeBinFile destFp rawBytes
      let _ ← OrbBin.PosixExt.chmod destFp.toString 0o600
      let canonPath := (← canonicalizeExistingPath? destFp.toString).getD destFp.toString
      let canonDir := (← canonicalizeExistingPath? stageDir.toString).getD stageDir.toString
      stRef.modify fun s =>
        let gf := if s.grantedUploadFiles.contains canonPath then s.grantedUploadFiles else s.grantedUploadFiles.push canonPath
        let gb := if s.grantedBrowseRoots.contains canonDir then s.grantedBrowseRoots else s.grantedBrowseRoots.push canonDir
        { s with grantedUploadFiles := gf, grantedBrowseRoots := gb }
      return .ok (.str canonPath)
    catch e =>
      return .error s!"Could not stage upload file from path: {e}"
  | "save_file_as" =>
    let destRaw := (args.fieldStr? "destPath").getD ""
    let nameRaw := (args.fieldStr? "name").getD ""
    let b64 := (args.fieldStr? "dataBase64").getD ""
    let targetPath : String :=
      if !destRaw.trimAscii.toString.isEmpty then destRaw.trimAscii.toString
      else if isSafeBasename nameRaw && !st.homeDir.trimAscii.toString.isEmpty then
        (System.FilePath.mk st.homeDir.trimAscii.toString / "Downloads" / nameRaw.trimAscii.toString).toString
      else ""
    if targetPath.isEmpty then
      return .ok .null
    match OrbBin.PosixExt.base64Decode? b64 with
    | none => return .error "Invalid base64 file data"
    | some bytes =>
      try
        let fp := System.FilePath.mk targetPath
        if let some parent := fp.parent then
          IO.FS.createDirAll parent
        IO.FS.writeBinFile fp bytes
        return .ok (.str fp.toString)
      catch e =>
        return .error s!"Could not save file: {e}"
  | "pick_working_directory" =>
    if st.hostOs != "linux" then
      return .ok .null
    let rawHint := ((args.fieldStr? "path").getD "").trimAscii.toString
    let initialDir? : Option String :=
      if !rawHint.isEmpty then some rawHint
      else if !st.homeDir.trimAscii.toString.isEmpty then some st.homeDir.trimAscii.toString
      else none
    let picked ← pickLinuxPaths "Choose Working Folder" true false initialDir?
    let some firstRaw := picked[0]?
      | return .ok .null
    let some rp ← canonicalizeExistingPath? firstRaw
      | return .ok .null
    let lst ← OrbBin.PosixExt.statPath rp
    if !lst.exists_ || !lst.isDir then
      return .ok .null
    if rp != "/" then
      stRef.modify fun s =>
        if s.grantedBrowseRoots.contains rp then s
        else { s with grantedBrowseRoots := s.grantedBrowseRoots.push rp }
    return .ok (.str rp)
  | "pick_upload_files" =>
    if st.hostOs != "linux" then
      return .ok (.arr #[])
    let initialDir? : Option String :=
      if !st.homeDir.trimAscii.toString.isEmpty then some st.homeDir.trimAscii.toString else none
    let picked ← pickLinuxPaths "Attach Files" false true initialDir?
    let mut items : Array JVal := #[]
    let mut canonGrants : Array String := #[]
    for rawPath in picked do
      let lst ← OrbBin.PosixExt.statPath rawPath
      if lst.exists_ && lst.isReg && !lst.isSymlink then
        if let some fpReal ← canonicalizeExistingPath? rawPath then
          if !canonGrants.contains fpReal then
            canonGrants := canonGrants.push fpReal
            let dispName := (System.FilePath.mk rawPath).fileName.getD ((System.FilePath.mk fpReal).fileName.getD "file")
            items := items.push (.obj #[("name", .str dispName), ("path", .str fpReal)])
    if !canonGrants.isEmpty then
      stRef.modify fun s =>
        let merged := canonGrants.foldl (fun acc f => if acc.contains f then acc else acc.push f) s.grantedUploadFiles
        { s with grantedUploadFiles := merged }
    return .ok (.arr items)
  | "pick_upload_folder" =>
    if st.hostOs != "linux" then
      return .ok (.obj #[("batch", .null), ("files", .arr #[])])
    let initialDir? : Option String :=
      if !st.homeDir.trimAscii.toString.isEmpty then some st.homeDir.trimAscii.toString else none
    let picked ← pickLinuxPaths "Attach Folder" true false initialDir?
    let some firstRaw := picked[0]?
      | return .ok (.obj #[("batch", .null), ("files", .arr #[])])
    let some rootCanon ← canonicalizeExistingPath? firstRaw
      | return .ok (.obj #[("batch", .null), ("files", .arr #[])])
    let lst ← OrbBin.PosixExt.statPath rootCanon
    if rootCanon == "/" || !lst.exists_ || !lst.isDir then
      return .ok (.obj #[("batch", .null), ("files", .arr #[])])
    let dispBase := (System.FilePath.mk firstRaw).fileName
    let walked ← walkFolderForUpload rootCanon dispBase
    let batchId ← randomUuidV4
    let allowedPairs : Array (String × String) := walked.map fun (_, fpReal, relPath, _) => (relPath, fpReal)
    stRef.modify fun s =>
      let kept := s.offeredUploadBatches.filter (fun (b, _, _) => b != batchId)
      { s with offeredUploadBatches := kept.push (batchId, #[rootCanon], allowedPairs) }
    let filesJson : Array JVal := walked.map fun (name, fpReal, relPath, sz) =>
      .obj #[
        ("name", .str name),
        ("path", .str fpReal),
        ("relative_path", .str relPath),
        ("size", JVal.nat sz)
      ]
    return .ok (.obj #[("batch", .str batchId), ("files", .arr filesJson)])
  | "voice_capability" =>
    let fakeMode := ((← OrbBin.PosixExt.getEnvNonEmpty "ORB_VOICE_FAKE").getD "") == "1"
    let arch ← detectHostArch
    let py? ← resolveVoicePython? st fakeMode
    let script? ← resolveVoiceScriptPath? st
    let modelDir ← resolveVoiceModelDir st
    let modelReady ← if fakeMode then pure true else isVoiceModelPresent modelDir
    let workerWarm ← voiceWorkerMutex.atomically do
      let cur ← get
      return cur.isSome
    let hasLinuxCohere ← (OrbBin.PosixExt.getEnvNonEmpty "VOICED_COHERE_LIB").map Option.isSome
    let nativeRec ← hasNativeVoiceRecorder
    let supported := fakeMode || (st.hostOs == "macos" && arch == "aarch64") || (st.hostOs == "linux" && (hasLinuxCohere || arch == "aarch64" || arch == "x86_64"))
    let reasonVal : JVal :=
      if !supported then .str "Speech-to-text requires Orb Desktop on Apple Silicon or Linux (aarch64/x86_64)."
      else .null
    let pyReady := py?.isSome && script?.isSome
    let effRepo := if st.hostOs == "linux" then pinnedLinuxVoiceModelRepo else pinnedVoiceModelRepo
    let effRev := if st.hostOs == "linux" then pinnedLinuxVoiceModelRevision else pinnedVoiceModelRevision
    return .ok (.obj #[
      ("supported", .bool supported),
      ("reason", reasonVal),
      ("platform", .str st.hostOs),
      ("arch", .str arch),
      ("python", match py? with | some p => .str p | none => .null),
      ("python_ready", .bool pyReady),
      ("native_recorder", .bool nativeRec),
      ("model_repo", .str effRepo),
      ("model_revision", .str effRev),
      ("model_dir", .str modelDir),
      ("model_ready", .bool modelReady),
      ("worker", .str (if workerWarm then "warm" else "off")),
      ("languages", .arr (supportedVoiceLanguages.map .str)),
      ("max_seconds", JVal.nat 120),
      ("idle_seconds", JVal.nat 600)
    ])
  | "voice_prewarm" =>
    match ← sendVoiceWorkerOp st "load" with
    | .ok res => return .ok res
    | .error e => return .error e
  | "voice_transcribe" =>
    let b64 := (args.fieldStr? "__binaryBase64").getD ((args.fieldStr? "audioBase64").getD "")
    let some wavBytes := OrbBin.PosixExt.base64Decode? b64
      | return .error "invalid_wav: missing or corrupt audio bytes"
    if wavBytes.isEmpty then
      return .error "empty_audio: no speech audio recorded"
    let hdrLang? := (args.field? "__headers").bind fun h =>
      (h.fieldStr? "x-language").orElse (fun _ => h.fieldStr? "X-Language")
    let lang := (hdrLang?.orElse (fun _ => args.fieldStr? "language")).getD "en"
    let cleanLang := if supportedVoiceLanguages.contains lang.trimAscii.toString.toLower then lang.trimAscii.toString.toLower else "en"
    match ← sendVoiceWorkerOp st "transcribe" #[("language", .str cleanLang), ("punctuation", .bool true)] wavBytes with
    | .ok res => return .ok res
    | .error e => return .error e
  | "voice_cancel" =>
    let killed ← cancelVoiceWorker
    return .ok (.bool killed)
  | "voice_record_start" =>
    let maxSecs := (args.fieldNat? "max_seconds").getD 120
    startVoiceRecorder maxSecs
  | "voice_record_level" =>
    return .ok (← pollVoiceRecorderLevel)
  | "voice_record_stop" =>
    stopVoiceRecorder
  | "voice_record_cancel" =>
    let cancelled ← cancelVoiceRecorder
    return .ok (.bool cancelled)
  | "software_inventory" =>
    let overrides := (args.field? "overrides").getD (.obj #[])
    let force := (args.fieldBool? "force").getD false
    let scanned ← scanLocalAgents st overrides force
    let nowMs := (← OrbBin.PosixExt.nowEpoch).toNat * 1000
    let appVer := (← OrbBin.PosixExt.getEnvNonEmpty "ORB_APP_VERSION").getD "0.13.0"
    let appPath ← try pure (some (← IO.appPath).toString) catch _ => pure none
    let components : Array JVal := scanned.map fun row =>
      let hid := (row.fieldStr? "id").getD ""
      let spec? := localHarnessSpecs.find? (fun (id, _, _, _, _) => id == hid)
      let dispName := match spec? with | some (_, nm, _, _, _) => nm | none => hid
      let instr := match spec? with | some (_, _, _, _, ins) => ins | none => ""
      let inst := (row.fieldBool? "installed").getD false
      .obj #[
        ("id", .str hid),
        ("name", .str dispName),
        ("version", (row.field? "version").getD .null),
        ("path", (row.field? "path").getD .null),
        ("installed", .bool inst),
        ("owner", .str "user"),
        ("update_supported", .bool false),
        ("latest", .null),
        ("release_error", .null),
        ("running", .arr #[]),
        ("instructions", .str instr),
        ("ready", .bool inst),
        ("ready_detail", .null)
      ]
    return .ok (.obj #[
      ("checked_at", JVal.nat nowMs),
      ("components", .arr components),
      ("runtime", .obj #[
        ("name", .str "Orb Desktop"),
        ("version", .str appVer),
        ("build", .str "lean4"),
        ("path", match appPath with | some p => .str p | none => .null),
        ("restart_required", .bool false),
        ("running", .arr #[])
      ]),
      ("jobs", .arr st.softwareJobs)
    ])
  | "software_update" =>
    return .error "Local CLI installations are managed externally (Homebrew, npm, or uv)."
  | "software_cancel" =>
    let jid := (args.fieldStr? "id").getD ""
    if !jid.isEmpty then
      stRef.modify fun s => { s with softwareJobs := s.softwareJobs.filter (fun j => j.fieldStr? "id" != some jid) }
    return .ok .null
  | "local_origin_list" =>
    ensurePersistedOriginsLoaded stRef
    let cur ← stRef.get
    let connObj := (args.field? "connection").getD args
    let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD cur.bridge.configuredTarget
    let tokRaw := (connObj.fieldStr? "token").getD ""
    let ep := normalizeEndpointKey epRaw
    let filtered := cur.localOrigins.filter (fun row => ep.isEmpty || row.endpoint.isEmpty || row.endpoint == ep)
    if !tokRaw.trimAscii.toString.isEmpty && epRaw.trimAscii.toString.startsWith "https://" &&
       !cur.unsupportedOriginSyncEndpoints.contains ep then
      for row in filtered do
        if row.localSyncPending && row.ackedSeq < row.syncSeq && !row.project.isEmpty &&
           !cur.syncingOriginIds.contains row.id then
          let mid := row.id
          discard <| IO.asTask do
            syncLocalOriginToCore stRef mid epRaw tokRaw 2
    return .ok (.arr (filtered.map LocalOriginEntry.toMissionJson))
  | "local_agents_scan" =>
    let cur ← stRef.get
    let homeOv? := if cur.homeDir.trimAscii.toString.isEmpty then none else some cur.homeDir.trimAscii.toString
    let reqObj := (args.field? "request").getD args
    let ov := (reqObj.field? "overrides").getD (.obj #[])
    let rows ← OrbBin.ClaudeControl.scanInstalledHarnesses ov homeOv?
    return .ok rows
  | "local_claude_models" =>
    let p := (args.fieldStr? "path").getD ""
    match ← OrbBin.ClaudeControl.probeClaudeModels p with
    | .ok models => return .ok (.arr (models.map fun (id, lbl) => .arr #[.str id, .str lbl]))
    | .error e => return .error e
  | "local_opencode_models" =>
    let cur ← stRef.get
    let homeOv? := if cur.homeDir.trimAscii.toString.isEmpty then none else some cur.homeDir.trimAscii.toString
    let p := (args.fieldStr? "path").getD ""
    match ← OrbBin.ClaudeControl.probeOpenCodeModels p homeOv? with
    | .ok models => return .ok (.arr (models.map fun (id, lbl) => .arr #[.str id, .str lbl]))
    | .error e => return .error e
  | "local_antigravity_models" =>
    let p := (args.fieldStr? "path").getD ""
    match ← OrbBin.ClaudeControl.probeAntigravityModels p with
    | .ok models => return .ok (.arr (models.map fun (id, lbl) => .arr #[.str id, .str lbl]))
    | .error e => return .error e
  | "local_agents_directory" =>
    let rawPath := ((args.fieldStr? "path").orElse (fun _ => (args.field? "request").bind (·.fieldStr? "path"))).getD ""
    let some rp ← canonicalizeExistingPath? rawPath
      | return .error "Selected local folder does not exist."
    if rp == "/" then
      return .error "Refusing root filesystem `/` as a working directory."
    let lst ← OrbBin.PosixExt.statPath rp
    if !lst.exists_ || !lst.isDir then
      return .error "Selected path is not a folder."
    stRef.modify fun s =>
      if s.grantedBrowseRoots.contains rp then s else { s with grantedBrowseRoots := s.grantedBrowseRoots.push rp }
    return .ok (.str rp)
  | "local_agents_workspace" =>
    let reqObj := (args.field? "request").getD args
    let rawSlug := (reqObj.fieldStr? "slug").getD "default"
    let slug := OrbBin.GitWorkspace.sanitizeGitToken rawSlug "default" 64
    let baseDir : System.FilePath :=
      match resolveOrbStateDir st with
      | some d => d / "workspaces" / slug
      | none =>
        let h := if st.homeDir.trimAscii.toString.isEmpty then "/tmp/orb-local" else s!"{st.homeDir.trimAscii.toString}/.orb"
        System.FilePath.mk h / "workspaces" / slug
    try
      IO.FS.createDirAll (baseDir / ".paloma" / "attach")
      let canon := (← canonicalizeExistingPath? baseDir.toString).getD baseDir.toString
      stRef.modify fun s =>
        if s.grantedBrowseRoots.contains canon then s else { s with grantedBrowseRoots := s.grantedBrowseRoots.push canon }
      return .ok (.str canon)
    catch e =>
      return .error s!"Could not create local workspace: {e}"
  | "local_agents_write" =>
    let reqObj := (args.field? "request").getD args
    let rootRaw := (reqObj.fieldStr? "root").getD ""
    let some rootReal ← canonicalizeExistingPath? rootRaw
      | return .error "Workspace folder does not exist"
    if rootReal == "/" then
      return .error "Refusing to write into `/`"
    let rootFp := System.FilePath.mk rootReal
    let files := (reqObj.fieldArr? "files").getD #[]
    let mut written : Array JVal := #[]
    let mut skipped : Array JVal := #[]
    for f in files do
      let relRaw := (f.fieldStr? "rel").getD ""
      match isSafeRelSubpath relRaw with
      | none => skipped := skipped.push (.str relRaw)
      | some cleanRel =>
        if isSecretRelPath cleanRel then
          skipped := skipped.push (.str cleanRel)
        else
          let content := (f.fieldStr? "content").getD ""
          let enc := (f.fieldStr? "encoding").getD "utf8"
          let maxLen := if enc == "base64" then 14 * 1024 * 1024 else 512 * 1024
          if content.utf8ByteSize > maxLen then
            skipped := skipped.push (.str cleanRel)
          else
            let bytes? : Option ByteArray :=
              if enc == "base64" then OrbBin.PosixExt.base64Decode? content
              else if enc == "utf8" || enc.isEmpty then some content.toUTF8
              else none
            match bytes? with
            | none =>
              if enc == "base64" then return .error "Invalid base64 attachment payload"
              else return .error "Unsupported attachment encoding"
            | some bytes =>
              let target := rootFp / cleanRel
              let okWrite ← try
                if let some parent := target.parent then
                  IO.FS.createDirAll parent
                  let some pReal ← canonicalizeExistingPath? parent.toString | pure false
                  if !isCanonicalWithinRoot pReal rootReal then pure false
                  else
                    let lst ← OrbBin.PosixExt.statPath target.toString
                    if lst.isSymlink then pure false
                    else
                      IO.FS.writeBinFile target bytes
                      pure true
                else pure false
              catch _ => pure false
              if okWrite then written := written.push (.str cleanRel)
              else skipped := skipped.push (.str cleanRel)
    return .ok (.obj #[
      ("binary_supported", .bool true),
      ("written", .arr written),
      ("skipped", .arr skipped)
    ])
  | "project_context_workers" =>
    return .ok (.arr #[])
  | "local_skill_source_files" =>
    let sname := (args.fieldStr? "name").getD ""
    let sourceId := (args.fieldStr? "sourceId").getD ""
    let rels := ((args.fieldArr? "rels").getD #[]).filterMap (·.asStr?)
    if !validSkillIdentifier sname || rels.isEmpty then
      return .ok (.arr #[])
    let envHome := (← IO.getEnv "HOME").getD ""
    let homeStr := if st.homeDir.trimAscii.toString.isEmpty then envHome else st.homeDir
    if homeStr.isEmpty then return .ok (.arr #[])
    let some (globalRel, _) := harnessSkillTargets sourceId | return .ok (.arr #[])
    let skillDir := System.FilePath.mk homeStr / globalRel / sname
    let some skillReal ← canonicalizeExistingPath? skillDir.toString | return .ok (.arr #[])
    let mut out : Array JVal := #[]
    for r in rels do
      if let some cleanRel := isSafeRelSubpath r then
        if !isSecretRelPath cleanRel then
          let fp := System.FilePath.mk skillReal / cleanRel
          let lst ← OrbBin.PosixExt.statPath fp.toString
          if lst.exists_ && lst.isReg && !lst.isSymlink then
            if let some fpReal ← canonicalizeExistingPath? fp.toString then
              if isCanonicalWithinRoot fpReal skillReal then
                let txt ← try IO.FS.readFile (System.FilePath.mk fpReal) catch _ => pure ""
                out := out.push (.obj #[("rel", .str cleanRel), ("content", .str txt)])
    return .ok (.arr out)
  | "browse_local_files" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let rootRaw := (args.fieldStr? "root").getD ""
    let reqObj := (args.field? "request").getD (.obj #[])
    let action := (reqObj.fieldStr? "action").getD "list"
    let relRaw := (reqObj.fieldStr? "path").getD ""
    if rootRaw.trimAscii.toString.isEmpty || (relRaw.splitOn "/").contains ".." || (relRaw.splitOn "\\").contains ".." then
      return .error "Invalid local browse path"
    let some rootReal ← checkCanonicalBrowseRoot curSt rootRaw
      | return .error "Local folder was not granted for browsing"
    let rootFp := System.FilePath.mk rootReal
    let cleanRel := (relRaw.replace "\\" "/" |>.splitOn "/").filter (fun s => !s.isEmpty && s != ".") |> String.intercalate "/"
    let targetFp := if cleanRel.isEmpty then rootFp else rootFp / cleanRel
    if action == "reveal" then
      let lst ← OrbBin.PosixExt.statPath targetFp.toString
      if !lst.exists_ || lst.isSymlink then
        return .error "Could not reveal this file"
      let some targetReal ← canonicalizeExistingPath? targetFp.toString
        | return .error "Could not reveal this file"
      if !isCanonicalWithinRoot targetReal rootReal then
        return .error "Refusing path outside browsed workspace"
      let parentDir := (System.FilePath.mk targetReal |>.parent.getD rootFp).toString
      match ← runDetachedRevealFile curSt.hostOs targetReal parentDir with
      | .ok () => return .ok (.obj #[])
      | .error _ => return .error "Could not reveal this file"
    else if action == "read" then
      let lst ← OrbBin.PosixExt.statPath targetFp.toString
      if !lst.exists_ || !lst.isReg || lst.isSymlink then
        return .error "Could not read local file"
      let some targetReal ← canonicalizeExistingPath? targetFp.toString
        | return .error "Could not read local file"
      if !isCanonicalWithinRoot targetReal rootReal then
        return .error "Refusing to read file outside browsed workspace"
      try
        let realFp := System.FilePath.mk targetReal
        let m ← realFp.metadata
        let totalSize := m.byteSize.toNat
        let maxPreview : Nat := 2 * 1024 * 1024
        let h ← IO.FS.Handle.mk realFp .read
        let sniff ← h.read (Nat.min totalSize 8192).toUSize
        let sniffNul := sniff.data.any (· == 0)
        if sniffNul then
          return .ok (.obj #[
            ("content", .null),
            ("binary", .bool true),
            ("truncated", .bool false),
            ("size", JVal.nat totalSize)
          ])
        let chunk ←
          if totalSize <= 8192 then pure sniff
          else do
            let rest ← h.read (Nat.min (totalSize - 8192) (maxPreview - 8192)).toUSize
            pure (sniff ++ rest)
        let hasNul := chunk.data.any (· == 0)
        match if hasNul then none else String.fromUTF8? chunk with
        | some content =>
          return .ok (.obj #[
            ("content", .str content),
            ("binary", .bool false),
            ("truncated", .bool (totalSize > maxPreview)),
            ("size", JVal.nat totalSize)
          ])
        | none =>
          return .ok (.obj #[
            ("content", .null),
            ("binary", .bool true),
            ("truncated", .bool false),
            ("size", JVal.nat totalSize)
          ])
      catch _ =>
        return .error "Could not read local file"
    else if action == "resolve" then
      let paths := (reqObj.fieldArr? "paths").getD #[]
      let mut results : Array JVal := #[]
      for pVal in paths do
        if let some refStr := pVal.asStr? then
          let hasDotDot := (refStr.splitOn "/").contains ".." || (refStr.splitOn "\\").contains ".."
          let cleanRef := (refStr.replace "\\" "/" |>.splitOn "/").filter (fun s => !s.isEmpty && s != "." && s != "..") |> String.intercalate "/"
          let cand := if cleanRef.isEmpty then rootFp else rootFp / cleanRef
          let existsSafe ←
            if hasDotDot || cleanRef.isEmpty then pure false
            else do
              let lst ← OrbBin.PosixExt.statPath cand.toString
              if !lst.exists_ || !lst.isReg || lst.isSymlink then pure false
              else
                match ← canonicalizeExistingPath? cand.toString with
                | some cr => pure (isCanonicalWithinRoot cr rootReal)
                | none => pure false
          let matchesArr : Array JVal :=
            if existsSafe then
              let fname := cand.fileName.getD cleanRef
              #[.obj #[("name", .str fname), ("path", .str cleanRef), ("kind", .str "file")]]
            else #[]
          results := results.push (.obj #[("reference", .str refStr), ("matches", .arr matchesArr)])
      return .ok (.obj #[("results", .arr results)])
    else
      let lstDir ← OrbBin.PosixExt.statPath targetFp.toString
      if !lstDir.exists_ || !lstDir.isDir || lstDir.isSymlink then
        return .error "Directory not found"
      let some targetReal ← canonicalizeExistingPath? targetFp.toString
        | return .error "Directory not found"
      if !isCanonicalWithinRoot targetReal rootReal then
        return .error "Refusing to list directory outside browsed workspace"
      try
        let dirEntries ← (System.FilePath.mk targetReal).readDir
        let mut out : Array JVal := #[]
        for entry in dirEntries do
          let name := entry.fileName
          if !name.isEmpty && name != "." && name != ".." then
            let elst ← OrbBin.PosixExt.statPath entry.path.toString
            if !elst.isSymlink then
              if let some erp ← canonicalizeExistingPath? entry.path.toString then
                if isCanonicalWithinRoot erp rootReal then
                  let m? ← try pure (some (← entry.path.metadata)) catch _ => pure none
                  let kind := if elst.isDir then "dir" else "file"
                  let sz := match m? with | some m => m.byteSize.toNat | none => 0
                  let entryPath := if cleanRel.isEmpty then name else s!"{cleanRel}/{name}"
                  out := out.push (.obj #[("name", .str name), ("path", .str entryPath), ("kind", .str kind), ("size", JVal.nat sz)])
        let sorted := out.qsort fun a b =>
          let ka := (a.fieldStr? "kind").getD "file"
          let kb := (b.fieldStr? "kind").getD "file"
          if ka != kb then ka == "dir"
          else ((a.fieldStr? "name").getD "") < ((b.fieldStr? "name").getD "")
        return .ok (.obj #[("entries", .arr sorted)])
      catch _ =>
        return .ok (.obj #[("entries", .arr #[])])
  | "local_machine_identity" =>
    let mid ← ensureMachineId stRef
    return .ok (.str mid)
  | "local_machine_transfer" =>
    handleLocalMachineTransfer stRef args
  | "project_context_file" | "project_context_status" | "project_context_sync"
  | "project_context_prepare" | "project_skills_prepare"
  | "project_context_disconnect" | "project_context_stop" =>
    -- Return `.null` when no local replica exists so callers cleanly use Core's `/api/projects/:slug/files` endpoints.
    return .ok .null
  | "local_session_git" =>
    let cwd := (args.fieldStr? "cwd").getD ""
    if cwd.trimAscii.toString.isEmpty then return .ok .null
    match ← readCommandStdout? "git" #["-C", cwd.trimAscii.toString, "rev-parse", "--show-toplevel"] with
    | none => return .ok .null
    | some top =>
      let repoName := (System.FilePath.mk top).fileName.getD top
      let branch? ← readCommandStdout? "git" #["-C", cwd.trimAscii.toString, "symbolic-ref", "--short", "HEAD"]
      let branchVal : JVal := match branch? with | some b => (if b.isEmpty then .null else .str b) | none => .null
      return .ok (.obj #[("repository", .str repoName), ("branch", branchVal)])
  | "mistral_usage_sign_in" =>
    return .ok .null
  | "github_oauth_sign_in" =>
    let apiUrl := ((args.fieldStr? "apiUrl").orElse (fun _ => args.fieldStr? "api_url")).getD st.bridge.configuredTarget
    let state? := args.fieldStr? "state"
    runGitHubDesktopOAuth st.hostOs apiUrl state?
  | "local_skills_status" =>
    let reqObj := (args.field? "request").getD args
    let libSkills := (reqObj.fieldArr? "library_skills").getD #[]
    let libraryLoadedFlag? := reqObj.fieldBool? "library_loaded"
    let requestedApiUrl? := (reqObj.fieldStr? "api_url").orElse (fun _ => reqObj.fieldStr? "apiUrl")
    let report ← buildLocalSkillsReport st libSkills requestedApiUrl? libraryLoadedFlag?
    return .ok report
  | "local_skills_sync" =>
    let reqObj := (args.field? "request").getD args
    let libSkills := (reqObj.fieldArr? "library_skills").getD #[]
    let libraryLoadedFlag? := reqObj.fieldBool? "library_loaded"
    let pruneRemoved := (reqObj.fieldBool? "prune_removed").getD false
    let replaceUnmanaged := ((reqObj.fieldArr? "replace_unmanaged").getD #[]).filterMap (·.asStr?)
    let mcpSess? := (reqObj.field? "mcp_session").filter (!·.isNull)
    let requestedApiUrl? := ((reqObj.fieldStr? "api_url").orElse (fun _ => reqObj.fieldStr? "apiUrl")).orElse
      (fun _ => mcpSess?.bind (·.fieldStr? "api_url"))
    let envHome := (← IO.getEnv "HOME").getD "/tmp"
    let homeStr := if st.homeDir.trimAscii.toString.isEmpty then envHome else st.homeDir
    let homeFp := System.FilePath.mk homeStr
    let (catalog, _) ← buildCanonicalSkillCatalog homeFp libSkills
    let desiredEntries := catalog.filter (·.desiredLocal)
    let desiredNames := desiredEntries.map (·.name)
    let prune := pruneRemoved && (libraryLoadedFlag?.getD (!libSkills.isEmpty))
    let mut harnessesUpdated : Nat := 0
    let mut skippedUnmanaged : Array String := #[]
    let mut skippedNames : Array String := #[]
    let mut pruned : Array String := #[]
    let removeManagedDirAtomic (gdir entPath : System.FilePath) (sname : String) : IO Bool := do
      let nonce ← IO.monoNanosNow
      let goneFp := gdir / s!".prev-{sname}-{nonce}"
      try
        IO.FS.rename entPath goneFp
        try IO.FS.removeDirAll goneFp catch _ => pure ()
        return true
      catch _ =>
        try
          IO.FS.removeDirAll entPath
          return true
        catch _ =>
          return false
    let reapStaleStaging (gdir : System.FilePath) : IO Unit := do
      let nowSec ← OrbBin.PosixExt.nowEpoch
      let entries ← try gdir.readDir catch _ => pure #[]
      for ent in entries do
        let fn := ent.fileName
        if fn.startsWith ".stage-" || fn.startsWith ".prev-" then
          let stEnt ← OrbBin.PosixExt.statPath ent.path.toString
          let idEnt ← OrbBin.PosixExt.statIdentity ent.path.toString
          if stEnt.exists_ && stEnt.isDir && !stEnt.isSymlink && idEnt.exists_ && nowSec > idEnt.mtime + 300 then
            try IO.FS.removeDirAll ent.path catch _ => pure ()
    for (hid, _) in skillHarnessDisplayNames do
      if let some (globalRel, _) := harnessSkillTargets hid then
        let gdir := homeFp / globalRel
        let gdirMeta ← OrbBin.PosixExt.statPath gdir.toString
        if !gdirMeta.isSymlink then
          try IO.FS.createDirAll gdir catch _ => pure ()
          let lockRes? ← withSkillDirFlock gdir do
            reapStaleStaging gdir
            let mut touchedHarness := false
            let mut localSkippedUnmanaged : Array String := #[]
            let mut localSkippedNames : Array String := #[]
            let mut localPruned : Array String := #[]
            for entry in desiredEntries do
              let sname := entry.name
              let sdir := gdir / sname
              let sdirSt ← OrbBin.PosixExt.statPath sdir.toString
              if sdirSt.isSymlink then
                -- Preserve unbroken user symlinks; replace broken ones.
                let targetExists ← sdir.pathExists
                if !targetExists then
                  if (← installSkillEntryAtomic gdir entry) then touchedHarness := true
              else if sdirSt.exists_ && sdirSt.isDir then
                let isManaged ← isManagedSkillDir sdir
                let bundleSame ← isInstalledSkillBundleSynced sdir entry
                if !isManaged then
                  if bundleSame then
                    -- Adopt identical unmanaged copy without overwriting reference files.
                    try IO.FS.writeFile (sdir / ".managed-by-orb-skills") "managed-by-orb-skills\n" catch _ => pure ()
                  else if replaceUnmanaged.contains sname then
                    if (← installSkillEntryAtomic gdir entry) then touchedHarness := true
                  else
                    let skipPath := s!"~/{globalRel}/{sname}"
                    localSkippedUnmanaged := localSkippedUnmanaged.push skipPath
                    localSkippedNames := localSkippedNames.push sname
                else
                  if !bundleSame then
                    if (← installSkillEntryAtomic gdir entry) then touchedHarness := true
              else
                if (← installSkillEntryAtomic gdir entry) then touchedHarness := true
            if prune then
              let entries ← try gdir.readDir catch _ => pure #[]
              for ent in entries do
                let sname := ent.fileName
                if !sname.startsWith "." && validSkillIdentifier sname && !(desiredNames.contains sname) then
                  let entSt ← OrbBin.PosixExt.statPath ent.path.toString
                  if entSt.exists_ && entSt.isDir && !entSt.isSymlink then
                    if (← isManagedSkillDir ent.path) then
                      if (← removeManagedDirAtomic gdir ent.path sname) then
                        touchedHarness := true
                        localPruned := localPruned.push s!"~/{globalRel}/{sname}"
            return (touchedHarness, localSkippedUnmanaged, localSkippedNames, localPruned)
          if let some (touchedHarness, lSkipPaths, lSkipNames, lPruned) := lockRes? then
            if touchedHarness then harnessesUpdated := harnessesUpdated + 1
            for sp in lSkipPaths do
              if !(skippedUnmanaged.contains sp) then skippedUnmanaged := skippedUnmanaged.push sp
            for sn in lSkipNames do
              if !(skippedNames.contains sn) then skippedNames := skippedNames.push sn
            for pp in lPruned do
              if !(pruned.contains pp) then pruned := pruned.push pp
    -- Also prune stale Orb-managed skills removed from the Library inside `~/.agents/skills`
    if prune then
      let agentsRel := ".agents/skills"
      let agentsDir := homeFp / agentsRel
      let agentsSt ← OrbBin.PosixExt.statPath agentsDir.toString
      if agentsSt.exists_ && agentsSt.isDir && !agentsSt.isSymlink then
        if let some extraPruned ← withSkillDirFlock agentsDir (do
            reapStaleStaging agentsDir
            let mut acc : Array String := #[]
            let entries ← try agentsDir.readDir catch _ => pure #[]
            for ent in entries do
              let sname := ent.fileName
              if !sname.startsWith "." && validSkillIdentifier sname && !(desiredNames.contains sname) then
                let entSt ← OrbBin.PosixExt.statPath ent.path.toString
                if entSt.exists_ && entSt.isDir && !entSt.isSymlink then
                  if (← isManagedSkillDir ent.path) then
                    if (← removeManagedDirAtomic agentsDir ent.path sname) then
                      acc := acc.push s!"~/{agentsRel}/{sname}"
            return acc) then
          for pp in extraPruned do
            if !(pruned.contains pp) then pruned := pruned.push pp
    let mut mcpErr? : Option String := none
    if let some sessObj := mcpSess? then
      if let .error e ← persistLocalMcpSession homeFp sessObj then
        mcpErr? := some e
    let mut mcpSyncedNow : Array String := #[]
    let credSt ← inspectLocalMcpCredential homeFp requestedApiUrl?
    if credSt.ready then
      if let some binPath ← resolveSandboxedMcpBin? st homeFp then
        mcpSyncedNow ← syncLocalHarnessesMcp homeFp binPath credSt.targetApiUrl credSt.role (replaceUnmanaged.contains "sandboxed")
    let syncedSkills := desiredNames.filter (fun n => !(skippedNames.contains n)) |>.size
    let report ← buildLocalSkillsReport st libSkills requestedApiUrl? libraryLoadedFlag?
    return .ok (.obj #[
      ("synced_skills", JVal.nat syncedSkills),
      ("harnesses_updated", JVal.nat harnessesUpdated),
      ("skipped_unmanaged", .arr (skippedUnmanaged.map .str)),
      ("pruned", .arr (pruned.map .str)),
      ("mcp_synced_harnesses", .arr (mcpSyncedNow.map .str)),
      ("mcp_error", match mcpErr? with | some e => .str e | none => .null),
      ("report", report)
    ])
  | "local_interaction" =>
    let runId := (((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).orElse
      (fun _ => args.fieldStr? "runId")).getD ""
    let reqId? := (((args.fieldStr? "request_id").orElse (fun _ => args.fieldStr? "requestId")).orElse
      (fun _ => (args.field? "payload").bind (·.fieldStr? "id")))
    let epoch? := (args.fieldUInt64? "session_epoch").orElse (fun _ => args.fieldUInt64? "sessionEpoch")
    let action? := (args.fieldStr? "action").map (·.trimAscii.toString.toLower)
    match action? with
    | none =>
      if reqId?.isNone then
        return .ok (st.activeInteractionJson runId)
      else
        let reqId := reqId?.getD ""
        let curEp := ((st.toolHub.findRun? runId.trimAscii.toString).map (·.currentEpoch)).getD 1
        let ep := epoch?.getD curEp
        let payload := ((args.field? "payload").orElse (fun _ => args.field? "request")).getD
          (.obj #[("id", .str reqId), ("method", .str ((args.fieldStr? "method").getD "questions")),
                  ("params", (args.field? "params").getD (.obj #[]))])
        let res : Except String JVal ← stRef.modifyGet fun s =>
          match s.toolHub.admitSlot runId ep reqId payload false with
          | .error e => (.error e, s)
          | .ok (slot, replayed, nextHub) =>
            let s' := ({ s with toolHub := nextHub }).publishInteractionSnapshot runId
            let body := (slot.toSummaryJson.setField "idempotent_replay" (.bool replayed)).setField
              "active_slots" (JVal.nat ((nextHub.findRun? runId.trimAscii.toString).map (·.activeCount) |>.getD 0))
            (.ok body, s')
        return res
    | some "register" | some "offer_early" =>
      let isEarly := action? == some "offer_early"
      let reqId := reqId?.getD ""
      let res : Except String JVal ← stRef.modifyGet fun s =>
        let curEp := ((s.toolHub.findRun? runId.trimAscii.toString).map (·.currentEpoch)).getD 1
        let ep := epoch?.getD curEp
        let payload := ((args.field? "payload").orElse (fun _ => args.field? "request")).getD
          (.obj #[("id", .str reqId), ("method", .str ((args.fieldStr? "method").getD "questions")),
                  ("params", (args.field? "params").getD (.obj #[]))])
        let hub0 : InteractiveToolHubState := match args.fieldNat? "max_cap" with
          | some cap =>
            let clamped := min cap 65535
            { s.toolHub with maxCap := UInt16.ofNat clamped }
          | none     => s.toolHub
        match hub0.admitSlot runId ep reqId payload isEarly with
        | .error e =>
          let sKeep := if hub0.maxCap ≥ 1 && hub0.maxCap ≤ 256 then { s with toolHub := hub0 } else s
          (.error e, sKeep)
        | .ok (slot, replayed, nextHub) =>
          let s' := ({ s with toolHub := nextHub }).publishInteractionSnapshot runId
          let body := (slot.toSummaryJson.setField "idempotent_replay" (.bool replayed)).setField
            "active_slots" (JVal.nat ((nextHub.findRun? runId.trimAscii.toString).map (·.activeCount) |>.getD 0))
          (.ok body, s')
      return res
    | some "respond" | some "answer" =>
      let reqId := reqId?.getD ""
      let ansVal := ((args.field? "answer").orElse (fun _ => args.field? "response")).getD .null
      let res : Except String JVal ← stRef.modifyGet fun s =>
        match s.toolHub.answerSlot runId epoch? reqId ansVal with
        | .error e => (.error e, s)
        | .ok (slot, nextHub) =>
          let s' := ({ s with toolHub := nextHub }).publishInteractionSnapshot runId
          (.ok slot.toSummaryJson, s')
      if res.isOk && !runId.trimAscii.toString.isEmpty then
        let mgr ← ensureWarmManager stRef
        discard <| OrbBin.ClaudeControl.respondToControlRequest mgr runId.trimAscii.toString reqId.trimAscii.toString ansVal
      return res
    | some "poll" =>
      let cleanRun := runId.trimAscii.toString
      match st.toolHub.findRun? cleanRun with
      | none =>
        return .ok (if reqId?.isSome then .null else .obj #[("run_id", .str cleanRun), ("session_epoch", JVal.uint64 1), ("active_slots", JVal.nat 0), ("slots", .arr #[])])
      | some tbl =>
        match reqId? with
        | some rq =>
          let targetEp := epoch?.getD tbl.currentEpoch
          match tbl.slots.find? (fun sl => sl.sessionEpoch == targetEp && sl.requestId == rq.trimAscii.toString) with
          | some sl => return .ok sl.toSummaryJson
          | none    => return .ok .null
        | none =>
          return .ok (.obj #[
            ("run_id", .str tbl.runId),
            ("session_epoch", JVal.uint64 tbl.currentEpoch),
            ("active_slots", JVal.nat tbl.activeCount),
            ("active_request", st.activeInteractionJson cleanRun),
            ("slots", .arr (tbl.slots.map InteractiveToolSlot.toSummaryJson))
          ])
    | some "cancel_run" =>
      let reason := (args.fieldStr? "reason").getD "run_cancelled"
      let bump := (args.fieldBool? "bump_epoch").getD true
      let out ← stRef.modifyGet fun s =>
        let (cancelledCount, nextEp, nextHub) := s.toolHub.cancelRunSlots runId reason bump
        let s' := ({ s with toolHub := nextHub }).publishInteractionSnapshot runId
        (.obj #[
          ("run_id", .str runId.trimAscii.toString),
          ("cancelled_slots", JVal.nat cancelledCount),
          ("session_epoch", JVal.uint64 nextEp)
        ], s')
      return .ok out
    | some "reconcile" =>
      let res : Except String JVal ← stRef.modifyGet fun s =>
        match s.toolHub.reconcileRun runId epoch? with
        | .error e => (.error e, s)
        | .ok (tbl, nextHub) =>
          let s' := { s with toolHub := nextHub }
          let activeArr := (tbl.slots.filter fun sl => sl.sessionEpoch == tbl.currentEpoch && sl.lifecycle.isActive).map
            InteractiveToolSlot.toSummaryJson
          (.ok (.obj #[
            ("run_id", .str tbl.runId),
            ("session_epoch", JVal.uint64 tbl.currentEpoch),
            ("active_slots", JVal.nat activeArr.size),
            ("active_request", s'.activeInteractionJson tbl.runId),
            ("pending", .arr activeArr),
            ("slots", .arr (tbl.slots.map InteractiveToolSlot.toSummaryJson))
          ]), s')
      return res
    | some other =>
      return .error s!"unsupported local_interaction action: {other}"
  | "local_interaction_answer" =>
    let runId := (((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).orElse
      (fun _ => args.fieldStr? "runId")).getD ""
    let reqId := ((args.fieldStr? "requestId").orElse (fun _ => args.fieldStr? "request_id")).getD ""
    let epoch? := (args.fieldUInt64? "session_epoch").orElse (fun _ => args.fieldUInt64? "sessionEpoch")
    let ansVal := ((args.field? "answer").orElse (fun _ => args.field? "response")).getD .null
    let res : Except String JVal ← stRef.modifyGet fun s =>
      match s.toolHub.answerSlot runId epoch? reqId ansVal with
      | .error e => (.error e, s)
      | .ok (_, nextHub) =>
        let s' := ({ s with toolHub := nextHub }).publishInteractionSnapshot runId
        (.ok .null, s')
    if res.isOk && !runId.trimAscii.toString.isEmpty then
      let mgr ← ensureWarmManager stRef
      discard <| OrbBin.ClaudeControl.respondToControlRequest mgr runId.trimAscii.toString reqId.trimAscii.toString ansVal
    return res
  | "local_wakeups_sync" =>
    return .ok (.obj #[("pending", .arr #[]), ("changed", .bool false), ("cancelled", .arr #[])])
  | "local_inbox_sync" =>
    return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
  | "local_wakeups_cancel" =>
    let cur ← stRef.get
    let connObj := (args.field? "connection").getD args
    let apiUrl := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD cur.bridge.configuredTarget
    let tok := ((connObj.fieldStr? "token").orElse (fun _ => connObj.fieldStr? "jwt")).getD ""
    let mid := ((args.fieldStr? "mission").orElse (fun _ => args.fieldStr? "mission_id")).getD ""
    let cancelTok := ((args.fieldStr? "cancelToken").orElse (fun _ => args.fieldStr? "cancel_token")).getD ""
    if mid.trimAscii.toString.isEmpty || apiUrl.trimAscii.toString.isEmpty || tok.trimAscii.toString.isEmpty then
      return .ok (.obj #[("cancelled", .arr #[])])
    match ← postCoreJson cur apiUrl tok s!"/api/control/missions/{mid}/continuations/cancel" (.obj #[]) with
    | .ok (status, _) =>
      if status >= 200 && status < 300 then
        let entry := .obj #[("mission", .str mid), ("token", .str cancelTok)]
        return .ok (.obj #[("cancelled", .arr (if cancelTok.isEmpty then #[] else #[entry]))])
      return .error s!"local_wakeups_cancel failed with status {status}"
    | .error e => return .error e
  | "local_wakeups_discard" =>
    let cur ← stRef.get
    let connObj := (args.field? "connection").getD args
    let apiUrl := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD cur.bridge.configuredTarget
    let tok := ((connObj.fieldStr? "token").orElse (fun _ => connObj.fieldStr? "jwt")).getD ""
    let reqId := ((args.fieldStr? "requestId").orElse (fun _ => (args.fieldStr? "request_id").orElse (fun _ => args.fieldStr? "id"))).getD ""
    if reqId.trimAscii.toString.isEmpty || apiUrl.trimAscii.toString.isEmpty || tok.trimAscii.toString.isEmpty then
      return .ok .null
    match ← postCoreJson cur apiUrl tok s!"/api/control/local-wakeups/{reqId}/discard" (.obj #[]) with
    | .ok (status, _) =>
      if status >= 200 && status < 300 || status == 404 then
        return .ok .null
      return .error s!"local_wakeups_discard failed with status {status}"
    | .error e => return .error e
  | "local_origin_confirm" =>
    ensurePersistedOriginsLoaded stRef
    let cur ← stRef.get
    let connObj := (args.field? "connection").getD args
    let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD cur.bridge.configuredTarget
    let ep := normalizeEndpointKey epRaw
    if let some statusNat := (args.fieldNat? "http_status").orElse (fun _ => args.fieldNat? "httpStatus") then
      let code := ((args.fieldStr? "conflict_code").orElse (fun _ => args.fieldStr? "conflictCode")).getD ""
      let statusU16 := UInt16.ofNat (min statusNat 65535)
      let targetId := ((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "mission_id")).getD ""
      match classifyLocalOriginConflict statusU16 code with
      | none => return .error "unclassified_local_origin_conflict"
      | some (tag, retryable) =>
        let tagName := conflictTagName tag
        if !targetId.trimAscii.toString.isEmpty then
          let stAfter ← stRef.modifyGet fun s =>
            let cleanId := targetId.trimAscii.toString
            let updated := s.localOrigins.map fun row =>
              if row.id == cleanId && (ep.isEmpty || row.endpoint.isEmpty || row.endpoint == ep) then
                { row with
                    localSyncPending := retryable
                    localRunActive := if retryable then row.localRunActive else false
                    status := if retryable then row.status else (if tag == 3 then "completed" else "failed")
                    lastConflictCode := some tagName
                    retryableConflict := retryable }
              else row
            let s' := { s with localOrigins := updated }
            (s', s')
          persistOriginsSnapshot stAfter
        return .ok (.obj #[
          ("conflict_tag", JVal.nat tag.toNat),
          ("conflict_code", .str tagName),
          ("retry", .bool retryable)
        ])
    let confs := (args.fieldArr? "confirmations").getD #[]
    let stAfter ← stRef.modifyGet fun s =>
      let nextRows := confs.foldl (fun acc c =>
        let cid := (c.fieldStr? "id").getD ""
        if cid.isEmpty then acc
        else
          let obsAt := (c.fieldUInt64? "observed_at").getD 0
          let isDel := (c.fieldBool? "deleted").getD false
          if isDel then
            acc.filter (fun row => !(row.id == cid && (ep.isEmpty || row.endpoint.isEmpty || row.endpoint == ep) && !row.localSyncPending))
          else
            acc.map fun row =>
              if row.id != cid || (!ep.isEmpty && !row.endpoint.isEmpty && row.endpoint != ep) then row
              else if row.localSyncPending && !(c.fieldBool? "synced").getD false then row
              else if obsAt < row.observedAt then row
              else
                let nextSt := (c.fieldStr? "status").getD row.status
                let nextTitle := match c.fieldStr? "title" with | some t => t | none => row.title
                let clearSync := (c.fieldBool? "synced").getD false
                let clearRun := (c.fieldBool? "run_active").getD (if clearSync then false else row.localRunActive)
                { row with
                    status := nextSt
                    title := nextTitle
                    localSyncPending := if clearSync then false else row.localSyncPending
                    localRunActive := clearRun
                    observedAt := obsAt }) s.localOrigins
      let s' := { s with localOrigins := nextRows }
      (s', s')
    persistOriginsSnapshot stAfter
    return .ok .null
  | "local_origin_disconnect" =>
    ensurePersistedOriginsLoaded stRef
    let connObj := (args.field? "connection").getD args
    let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD ""
    let ep := normalizeEndpointKey epRaw
    let stAfter ← stRef.modifyGet fun s =>
      let nextCl :=
        if ep.isEmpty || s.clientLink.endpoint == ep then
          { s.clientLink with connected := false }
        else
          s.clientLink
      let nextRows :=
        if ep.isEmpty then #[]
        else s.localOrigins.filter (fun row => row.endpoint != ep)
      let s' := { s with clientLink := nextCl, localOrigins := nextRows }
      (s', s')
    persistOriginsSnapshot stAfter
    return .ok .null
  | "local_agents_stop" =>
    ensurePersistedOriginsLoaded stRef
    let runId := (((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).orElse
      (fun _ => args.fieldStr? "runId")).getD ""
    if !runId.trimAscii.toString.isEmpty then
      let cleanId := runId.trimAscii.toString
      let bump := (args.fieldBool? "bump_epoch").getD true
      let stAfter ← stRef.modifyGet fun s =>
        let (_, _, nextHub) := s.toolHub.cancelRunSlots cleanId "stopped" bump
        let nextOrigins := s.localOrigins.map fun row =>
          if row.id == cleanId then
            { row with
              localRunActive := false
              status := if row.status == "active" then "interrupted" else row.status
              syncSeq := if row.localSyncPending && row.status == "active" then row.syncSeq + 1 else row.syncSeq }
          else row
        let s' := ({ s with toolHub := nextHub, localOrigins := nextOrigins }).publishInteractionSnapshot cleanId
        (s', s')
      let mgr ← ensureWarmManager stRef
      OrbBin.ClaudeControl.stopHarnessRun mgr cleanId
      persistOriginsSnapshot stAfter
    return .ok .null
  | "local_run_reconcile" =>
    let runId := (((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).orElse
      (fun _ => args.fieldStr? "runId")).getD ""
    let epoch? := (args.fieldUInt64? "session_epoch").orElse (fun _ => args.fieldUInt64? "sessionEpoch")
    let includeSummary := (args.fieldBool? "include_slots").getD (epoch?.isSome)
    if runId.trimAscii.toString.isEmpty then
      return .ok .null
    let cleanRunId := runId.trimAscii.toString
    if !includeSummary then
      let mgr ← ensureWarmManager stRef
      if let some activeRs ← OrbBin.ClaudeControl.getRunState? mgr cleanRunId then
        if !activeRs.done then
          return .error "This mission is still running locally or waiting for your answer."
    let res : Except String JVal ← stRef.modifyGet fun s =>
      match s.toolHub.reconcileRun cleanRunId epoch? with
      | .error e => (.error e, s)
      | .ok (tbl, nextHub) =>
        let s' := { s with toolHub := nextHub }
        if includeSummary then
          let activeArr := (tbl.slots.filter fun sl => sl.sessionEpoch == tbl.currentEpoch && sl.lifecycle.isActive).map
            InteractiveToolSlot.toSummaryJson
          (.ok (.obj #[
            ("run_id", .str tbl.runId),
            ("session_epoch", JVal.uint64 tbl.currentEpoch),
            ("active_slots", JVal.nat activeArr.size),
            ("active_request", s'.activeInteractionJson tbl.runId),
            ("pending", .arr activeArr)
          ]), s')
        else
          (.ok (.bool false), s')
    match res with
    | .error e => return .error e
    | .ok outJv =>
      if includeSummary then
        return .ok outJv
      ensurePersistedOriginsLoaded stRef
      let curSt ← stRef.get
      let connObj := (args.field? "connection").getD args
      let epRaw := ((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD curSt.bridge.configuredTarget
      let tokRaw := (connObj.fieldStr? "token").getD ""
      match ← reconcileCoreClientRunIfSupported stRef cleanRunId epRaw tokRaw with
      | .error e => return .error e
      | .ok (some settled) => return .ok (.bool settled)
      | .ok none => return .ok (.bool false)
  | "local_agents_poll" =>
    let runId := (((args.fieldStr? "id").orElse (fun _ => args.fieldStr? "run_id")).orElse
      (fun _ => args.fieldStr? "runId")).getD ""
    if runId.trimAscii.toString.isEmpty then
      return .error "no local run"
    let mgr ← ensureWarmManager stRef
    match ← OrbBin.ClaudeControl.getRunState? mgr runId.trimAscii.toString with
    | some rs => return .ok rs.toPollJVal
    | none => return .error "no local run"
  | "local_codex_speed_options" =>
    return .ok (.obj #[
      ("tiers", .arr #[
        .obj #[("id", .str "standard"), ("available", .bool true)],
        .obj #[("id", .str "fast"), ("available", .bool true)]
      ])
    ])
  | "local_agents_cyber_capabilities" =>
    return .ok (JVal.nat 2)
  | "local_invocable_skills" =>
    let cwd := (args.fieldStr? "cwd").getD "."
    let harness := (args.fieldStr? "harness").getD ""
    let some home ← OrbBin.PosixExt.firstEnvNonEmpty ["ORB_SKILLS_TEST_HOME", "HOME"]
      | do
        if !st.homeDir.isEmpty then
          match ← invocableSkillsIn (System.FilePath.mk st.homeDir) (System.FilePath.mk cwd) harness with
          | .error e => return .error e
          | .ok skills =>
            return .ok (.arr (skills.map fun s => .obj #[
              ("name", .str s.name),
              ("description", match s.description with | some d => .str d | none => .null),
              ("path", .str s.path)
            ]))
        return .error "HOME is not set"
    match ← invocableSkillsIn (System.FilePath.mk home) (System.FilePath.mk cwd) harness with
    | .error e => return .error e
    | .ok skills =>
      return .ok (.arr (skills.map fun s => .obj #[
        ("name", .str s.name),
        ("description", match s.description with | some d => .str d | none => .null),
        ("path", .str s.path)
      ]))
  | "local_origin_launch" | "local_run_launch" =>
    handleLocalLaunch stRef cmd args
  | "local_checkpoints_list" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let cwdRaw := (args.fieldStr? "cwd").getD ""
    let some safeCwd ← checkCanonicalBrowseRoot curSt cwdRaw
      | return .error "Local folder was not granted for checkpoints"
    let mid := ((args.fieldStr? "mission_id").orElse (fun _ => args.fieldStr? "id")).getD ""
    match ← OrbBin.GitWorkspace.listCheckpoints safeCwd mid with
    | .ok cps => return .ok (.obj #[("checkpoints", .arr (cps.map OrbBin.GitWorkspace.CheckpointMeta.toJVal))])
    | .error e => return .error e
  | "local_checkpoint_diff" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let cwdRaw := (args.fieldStr? "cwd").getD ""
    let some safeCwd ← checkCanonicalBrowseRoot curSt cwdRaw
      | return .error "Local folder was not granted for checkpoint diff"
    let fromRef := ((args.fieldStr? "from_ref").orElse (fun _ => args.fieldStr? "fromRef")).getD "HEAD"
    let toRef := ((args.fieldStr? "to_ref").orElse (fun _ => args.fieldStr? "toRef")).getD "WORKTREE"
    let since? := (args.fieldUInt64? "since_epoch").orElse (fun _ => args.fieldUInt64? "sinceEpoch")
    match ← OrbBin.GitWorkspace.diffCheckpoints safeCwd fromRef toRef since? with
    | .ok rep => return .ok rep.toJVal
    | .error e => return .error e
  | "local_checkpoint_restore" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let cwdRaw := (args.fieldStr? "cwd").getD ""
    let some safeCwd ← checkCanonicalBrowseRoot curSt cwdRaw
      | return .error "Local folder was not granted for checkpoint restore"
    let mid := ((args.fieldStr? "mission_id").orElse (fun _ => args.fieldStr? "id")).getD "local"
    let targetRef := ((args.fieldStr? "ref").orElse (fun _ => args.fieldStr? "target_ref")).getD ""
    let turn? := args.fieldNat? "turn"
    match ← OrbBin.GitWorkspace.restoreCheckpoint safeCwd mid targetRef turn? with
    | .ok res => return .ok res
    | .error e => return .error e
  | "local_worktree_status" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let cwdRaw := (args.fieldStr? "cwd").getD ""
    let some safeCwd ← checkCanonicalBrowseRoot curSt cwdRaw
      | return .error "Local folder was not granted for worktree status"
    let mid := ((args.fieldStr? "mission_id").orElse (fun _ => args.fieldStr? "id")).getD "new"
    let preferWt := ((args.fieldBool? "prefer_worktree").orElse (fun _ => args.fieldBool? "preferWorktree")).getD false
    let mgr ← ensureWarmManager stRef
    let otherCwds ← OrbBin.ClaudeControl.activeRunCwdsExcept mgr mid
    let stWt ← OrbBin.GitWorkspace.inspectWorktreeStatus safeCwd mid otherCwds preferWt
    return .ok stWt.toJVal
  | "local_worktree_create" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let cwdRaw := (args.fieldStr? "cwd").getD ""
    let some safeCwd ← checkCanonicalBrowseRoot curSt cwdRaw
      | return .error "Local folder was not granted for worktree creation"
    let mid := ((args.fieldStr? "mission_id").orElse (fun _ => args.fieldStr? "id")).getD "new"
    let baseBranch? := (args.fieldStr? "base_branch").orElse (fun _ => args.fieldStr? "baseBranch")
    match ← OrbBin.GitWorkspace.createMissionWorktree safeCwd mid baseBranch? with
    | .ok wt =>
      if let some wtCanon ← canonicalizeExistingPath? wt.worktreePath then
        if wtCanon != "/" then
          stRef.modify fun s =>
            if s.grantedBrowseRoots.contains wtCanon then s else { s with grantedBrowseRoots := s.grantedBrowseRoots.push wtCanon }
      return .ok wt.toJVal
    | .error e => return .error e
  | "local_worktree_remove" =>
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let curSt ← stRef.get
    let wtPath := ((args.fieldStr? "worktree_path").orElse (fun _ => args.fieldStr? "path")).getD ""
    let some wtCanon ← checkCanonicalBrowseRoot curSt wtPath
      | return .error "Worktree folder was not granted"
    let force := (args.fieldBool? "force").getD false
    match ← OrbBin.GitWorkspace.removeMissionWorktree wtCanon force with
    | .ok res => return .ok res
    | .error e => return .error e
  | "local_permission_mode_set" =>
    let mid := ((args.fieldStr? "mission_id").orElse (fun _ => args.fieldStr? "id")).getD ""
    let rawMode := (args.fieldStr? "mode").getD "bypassPermissions"
    let parsedMode := OrbBin.ClaudeControl.parsePermissionMode rawMode
    let mgr ← ensureWarmManager stRef
    let ok ← OrbBin.ClaudeControl.setSessionPermissionMode mgr mid parsedMode
    if !mid.trimAscii.toString.isEmpty then
      let stBind ← stRef.modifyGet fun (s : LocaldState) =>
        let nextEntries := s.bindingsEntries.map fun (bk, (bv : JVal)) =>
          if bk == mid.trimAscii.toString then (bk, JVal.setField bv "permissionMode" (.str parsedMode.toUiWire)) else (bk, bv)
        let s' := { s with bindingsEntries := nextEntries }
        (s', s')
      persistBindingsSnapshot stBind
    return .ok (.obj #[("ok", .bool ok), ("mode", .str parsedMode.toUiWire)])
  | _ =>
    if supportedDesktopCommands.contains cmd then
      return .error s!"{cmd} is not supported in this local runtime"
    else
      return .error s!"unknown desktop command: {cmd}"

def ensurePersistedConnectionLoaded (stRef : IO.Ref LocaldState) : IO Unit := do
  let st ← stRef.get
  if st.connectionJson != .null then return ()
  match connectionFilePath? st with
  | none => pure ()
  | some path =>
    if !(← path.pathExists) then return ()
    try
      let raw ← IO.FS.readFile path
      match OrbBin.Json.parse raw.trimAscii.toString with
      | .ok jv =>
        noteConnection stRef jv
        let saved := canonicalDesktopConnection jv
        let cleanUrl := OrbBin.PosixExt.stripTrailingSlash ((saved.fieldStr? "api_url").getD "").trimAscii.toString
        if cleanUrl.startsWith "https://" && !(cleanUrl.toList.any (fun (c : Char) => c.toNat ≤ 0x20 || c.toNat == 0x7F)) then
          stRef.modify fun s =>
            let b := { s.bridge with configuredTarget := cleanUrl, failoverOrigins := candidateOriginsFor cleanUrl }
            { s with bridge := b }
      | .error _ => pure ()
    catch _ => pure ()

private def resolveActiveCoreConnection (stRef : IO.Ref LocaldState) (args : JVal) : IO (String × String) := do
  ensurePersistedConnectionLoaded stRef
  let cur ← stRef.get
  let connObj := (args.field? "connection").getD args
  let argUrl := (((connObj.fieldStr? "api_url").orElse (fun _ => connObj.fieldStr? "apiUrl")).getD "").trimAscii.toString
  let argTok := (((connObj.fieldStr? "token").orElse (fun _ => connObj.fieldStr? "jwt")).getD "").trimAscii.toString
  let (sessEp, sessTok) ← latestSessionRef.get
  let saved := canonicalDesktopConnection cur.connectionJson
  let savedUrl := ((saved.fieldStr? "api_url").getD "").trimAscii.toString
  let savedTok := ((saved.fieldStr? "token").getD "").trimAscii.toString
  let rawUrl :=
    if !argUrl.isEmpty then argUrl
    else if !savedUrl.isEmpty then savedUrl
    else if !sessEp.isEmpty then sessEp
    else cur.bridge.configuredTarget.trimAscii.toString
  let apiUrl := OrbBin.PosixExt.stripTrailingSlash rawUrl
  let baseTok :=
    if !argTok.isEmpty then argTok
    else if !sessTok.isEmpty then sessTok
    else savedTok
  let tok ← freshSessionToken apiUrl baseTok
  return (apiUrl, tok.trimAscii.toString)

private def handleLocalWakeupsSync (stRef : IO.Ref LocaldState) (args : JVal) : IO (Except String JVal) := do
  ensurePersistedOriginsLoaded stRef
  let (apiUrl, tok) ← resolveActiveCoreConnection stRef args
  let cur ← stRef.get
  let connObj := .obj #[("api_url", .str apiUrl), ("token", .str tok)]
  if apiUrl.trimAscii.toString.isEmpty || tok.trimAscii.toString.isEmpty then
    return .ok (.obj #[("pending", .arr #[]), ("changed", .bool false), ("cancelled", .arr #[])])
  let .ok (status, body) ← getCoreJson cur apiUrl tok "/api/control/local-wakeups"
    | return .ok (.obj #[("pending", .arr #[]), ("changed", .bool false), ("cancelled", .arr #[])])
  if status < 200 || status >= 300 then
    return .ok (.obj #[("pending", .arr #[]), ("changed", .bool false), ("cancelled", .arr #[])])
  let .ok parsed := OrbBin.Json.parseBytes body
    | return .ok (.obj #[("pending", .arr #[]), ("changed", .bool false), ("cancelled", .arr #[])])
  let items := (parsed.fieldArr? "items").getD #[]
  let mut pending : Array JVal := #[]
  let mut changed := false
  for item in items do
    let cid := (item.fieldStr? "id").getD ""
    let mid := ((item.fieldStr? "mission_id").orElse (fun _ => item.fieldStr? "mission")).getD ""
    let isDue := (item.fieldBool? "due").getD false
    let backend := (item.fieldStr? "backend").getD ""
    let workDir := (item.fieldStr? "working_directory").getD ""
    let modelOv := (item.fieldStr? "model_override").getD ""
    let modelEff := (item.fieldStr? "model_effort").getD ""
    let sessionId := (item.fieldStr? "session_id").getD ""
    let reason := (item.fieldStr? "reason").getD ""
    let prompt := (item.fieldStr? "prompt").getD ""
    let trig := (item.fieldStr? "trigger").getD "time"
    let dueAt := (item.field? "due_at").getD .null
    let curNow ← stRef.get
    let alreadyRunningLocally := curNow.localOrigins.any (fun r => r.id == mid && r.localRunActive)
    let mut fired := false
    if isDue && !cid.isEmpty && !mid.isEmpty && !backend.isEmpty && !alreadyRunningLocally then
      let defBin := defaultBinaryForLocalHarness backend
      if let some binPath ← OrbBin.ClaudeControl.resolveHarnessBinary? defBin none then
        match ← postCoreJson curNow apiUrl tok s!"/api/control/local-wakeups/{cid}/claim" (.obj #[]) with
        | .ok (claimSt, claimBody) =>
          if claimSt >= 200 && claimSt < 300 then
            let claimPrompt :=
              match OrbBin.Json.parseBytes claimBody with
              | .ok cj =>
                let cp := (cj.fieldStr? "prompt").getD ""
                if cp.trimAscii.toString.isEmpty then prompt else cp
              | .error _ => prompt
            let effCwd :=
              if !workDir.trimAscii.toString.isEmpty then workDir
              else (curNow.localOrigins.find? (fun o => o.id == mid)).map (·.workingDirectory) |>.getD "."
            let launchReq : JVal := .obj #[
              ("id", .str mid),
              ("harness", .str backend),
              ("bin", .str binPath),
              ("cwd", .str effCwd),
              ("prompt", .str claimPrompt),
              ("model", .str modelOv),
              ("effort", .str modelEff),
              ("session_id", .str sessionId),
              ("spawn", .bool true),
              ("connection", connObj)
            ]
            match ← dispatchRpcCommandCore stRef "local_run_launch" (.obj #[("request", launchReq), ("connection", connObj)]) none with
            | .ok _ =>
              fired := true
              changed := true
            | .error _ => pure ()
        | .error _ => pure ()
    if !fired then
      pending := pending.push (.obj #[
        ("id", .str cid),
        ("mission", .str mid),
        ("due_at", dueAt),
        ("trigger", .str trig),
        ("reason", .str reason),
        ("prompt", .str prompt),
        ("status", .str "armed")
      ])
  return .ok (.obj #[
    ("pending", .arr pending),
    ("changed", .bool changed),
    ("cancelled", .arr #[])
  ])

/-- Poll Core's client inbox (`POST /api/control/client-inbox`) for messages and `resume` prompts
    sent via Core to `placement_kind = 'client'` missions owned by this computer, start each idle
    mission's next local turn through `local_run_launch`, and acknowledge receipt only after launch. -/
def handleLocalInboxSync (stRef : IO.Ref LocaldState) (args : JVal) : IO (Except String JVal) :=
  clientInboxSyncMutex.atomically do
    ensurePersistedBindingsLoaded stRef
    ensurePersistedOriginsLoaded stRef
    let (apiUrl, tok0) ← resolveActiveCoreConnection stRef args
    if apiUrl.isEmpty || tok0.isEmpty || !apiUrl.startsWith "https://" then
      return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
    let tokRef ← IO.mkRef tok0
    let postCoreWithRefresh (path : String) (body : JVal) : IO (Except String (Nat × ByteArray)) := do
      let t1 ← tokRef.get
      let st1 ← stRef.get
      match ← postCoreJson st1 apiUrl t1 path body with
      | .error e => return .error e
      | .ok (401, b401) =>
        match ← refreshDesktopSession stRef apiUrl t1 (fun p b => postCoreJson st1 apiUrl "" p b) with
        | .ok rjv =>
          if let some nextTok := (rjv.fieldStr? "token").filter (!·.trimAscii.toString.isEmpty) then
            tokRef.set nextTok
            let st2 ← stRef.get
            return ← postCoreJson st2 apiUrl nextTok path body
          return .ok (401, b401)
        | .error _ => return .ok (401, b401)
      | .ok okPair => return .ok okPair
    let clientUuid ← ensureMachineId stRef
    let stSnap ← stRef.get
    let mut knownIds : Array String := #[]
    for (bid, _) in stSnap.bindingsEntries do
      let cleanBid := bid.trimAscii.toString
      if !cleanBid.isEmpty && !knownIds.contains cleanBid && knownIds.size < 256 then
        knownIds := knownIds.push cleanBid
    for orig in stSnap.localOrigins do
      if !orig.localSyncPending && !orig.syncLocalOnly && !orig.id.isEmpty && !knownIds.contains orig.id && knownIds.size < 256 then
        knownIds := knownIds.push orig.id
    let inboxReq : JVal := .obj #[
      ("op", .str "inbox_all"),
      ("client_id", .str clientUuid),
      ("known_mission_ids", .arr (knownIds.map .str))
    ]
    let anchorId? :=
      (stSnap.localOrigins.find? (fun r => !r.localSyncPending && !r.syncLocalOnly && !r.id.isEmpty)).map (·.id)
    let mut useLegacyAnchor := false
    let inboxResp ← match ← postCoreWithRefresh "/api/control/client-inbox" inboxReq with
      | .ok (stCode, body) =>
        if (stCode == 404 || stCode == 405) && anchorId?.isSome then
          useLegacyAnchor := true
          postCoreWithRefresh s!"/api/control/missions/{anchorId?.getD ""}/client-run" inboxReq
        else
          pure (.ok (stCode, body))
      | .error e => pure (.error e)
    let .ok (status, body) := inboxResp
      | return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
    if status < 200 || status >= 300 then
      return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
    let .ok parsed := OrbBin.Json.parseBytes body
      | return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
    let messages := (parsed.fieldArr? "messages").getD #[]
    if messages.isEmpty then
      return .ok (.obj #[("delivered", JVal.nat 0), ("changed", .bool false)])
    let nowSec ← OrbBin.PosixExt.nowEpoch
    clientInboxBackoffRef.modify fun xs => xs.filter (fun (_, untilSec) => untilSec > nowSec)
    let backoffs ← clientInboxBackoffRef.get
    let mgr ← ensureWarmManager stRef
    let mut deliveredCount : Nat := 0
    let mut changed := false
    for item in messages do
      let msgId := ((item.fieldStr? "id").getD "").trimAscii.toString
      let mid := (((item.fieldStr? "target_mission_id").orElse (fun _ => item.fieldStr? "mission_id")).getD "").trimAscii.toString
      let content := (item.fieldStr? "content").getD ""
      if !msgId.isEmpty && !mid.isEmpty && !content.trimAscii.toString.isEmpty &&
          !(backoffs.any (fun (k, untilSec) => k == msgId && untilSec > nowSec)) then
        let curNow ← stRef.get
        let activeRun ← OrbBin.ClaudeControl.getRunState? mgr mid
        let alreadyRunning := activeRun.any (!·.done) || curNow.localOrigins.any (fun r => r.id == mid && r.localRunActive)
        if !alreadyRunning then
          let bind? := (curNow.bindingsEntries.find? (fun (k, _) => k == mid)).map Prod.snd
          let origin? := curNow.localOrigins.find? (fun r => r.id == mid)
          let mut itemBackend := ((item.fieldStr? "backend").getD "").trimAscii.toString
          let mut itemWorkDir := ((item.fieldStr? "working_directory").getD "").trimAscii.toString
          let mut itemModel := ((item.fieldStr? "model_override").getD "").trimAscii.toString
          let mut itemEffort := ((item.fieldStr? "model_effort").getD "").trimAscii.toString
          let mut itemSession := ((item.fieldStr? "session_id").getD "").trimAscii.toString
          if itemBackend.isEmpty && bind?.isNone && origin?.isNone then
            let curTok ← tokRef.get
            if let .ok (200, mBody) ← getCoreJson curNow apiUrl curTok s!"/api/control/missions/{mid}?include_history=false" then
              if let .ok mJv := OrbBin.Json.parseBytes mBody then
                itemBackend := ((mJv.fieldStr? "backend").getD "").trimAscii.toString
                itemWorkDir := ((mJv.fieldStr? "working_directory").getD "").trimAscii.toString
                itemModel := ((mJv.fieldStr? "model_override").getD "").trimAscii.toString
                itemEffort := ((mJv.fieldStr? "model_effort").getD "").trimAscii.toString
                itemSession := ((mJv.fieldStr? "session_id").getD "").trimAscii.toString
          let harness :=
            if !itemBackend.isEmpty then itemBackend
            else ((bind?.bind (·.fieldStr? "harness")).orElse (fun _ => origin?.map (·.backend))).getD ""
          let savedBin := ((bind?.bind (·.fieldStr? "bin")).getD "").trimAscii.toString
          let binPath? ←
            if !savedBin.isEmpty && (← (System.FilePath.mk savedBin).pathExists) then
              pure (some savedBin)
            else if harness.isEmpty then
              pure none
            else
              OrbBin.ClaudeControl.resolveHarnessBinary? (defaultBinaryForLocalHarness harness) none
          let rawCwd :=
            if !itemWorkDir.isEmpty then itemWorkDir
            else ((bind?.bind (·.fieldStr? "cwd")).orElse (fun _ => origin?.map (·.workingDirectory))).getD ""
          let expandedCwd :=
            if rawCwd == "~" && !curNow.homeDir.isEmpty then curNow.homeDir
            else if rawCwd.startsWith "~/" && !curNow.homeDir.isEmpty then
              curNow.homeDir ++ (rawCwd.drop 1).toString
            else rawCwd
          let validCwd? ← do
            if expandedCwd.isEmpty then pure none
            else
              match ← canonicalizeExistingPath? expandedCwd with
              | none => pure none
              | some rp =>
                if rp == "/" then pure none
                else
                  let lst ← OrbBin.PosixExt.statPath rp
                  pure (if lst.exists_ && lst.isDir then some rp else none)
          match binPath?, validCwd? with
          | some binPath, some effCwd =>
            let modelOv :=
              if !itemModel.isEmpty then itemModel
              else ((bind?.bind (·.fieldStr? "model")).orElse (fun _ => origin?.bind (·.modelOverride))).getD ""
            let modelEff :=
              if !itemEffort.isEmpty then itemEffort
              else ((bind?.bind (·.fieldStr? "effort")).orElse (fun _ => origin?.bind (·.modelEffort))).getD ""
            let boundSid := ((bind?.bind (·.fieldStr? "sessionId")).getD "").trimAscii.toString
            let effSid := if !boundSid.isEmpty then boundSid else itemSession
            let permMode := (bind?.bind (·.fieldStr? "permissionMode")).getD "bypassPermissions"
            let planMode := (bind?.bind (·.fieldBool? "planMode")).getD false
            let curTok ← tokRef.get
            let connJv : JVal := .obj #[("api_url", .str apiUrl), ("token", .str curTok)]
            let mut reqFields : Array (String × JVal) := #[
              ("id", .str mid),
              ("harness", .str harness),
              ("bin", .str binPath),
              ("cwd", .str effCwd),
              ("prompt", .str content),
              ("display_prompt", .str content),
              ("message_id", .str msgId),
              ("model", .str modelOv),
              ("effort", .str modelEff),
              ("session_id", .str effSid),
              ("permission_mode", .str permMode),
              ("planMode", .bool planMode),
              ("spawn", .bool true),
              ("connection", connJv)
            ]
            if let some acctSrc := (bind?.bind (·.fieldStr? "accountSource")).filter (!·.trimAscii.toString.isEmpty) then
              reqFields := reqFields.push ("account_source", .str acctSrc)
            match ← dispatchRpcCommandCore stRef "local_run_launch" (.obj #[("request", .obj reqFields), ("connection", connJv)]) none with
            | .ok _ =>
              clientInboxBackoffRef.modify fun xs => xs.filter (fun (k, _) => k != msgId)
              let ackReq : JVal := .obj #[
                ("op", .str "received"),
                ("client_id", .str clientUuid),
                ("mission_id", .str mid),
                ("message_id", .str msgId)
              ]
              let ackPath := if useLegacyAnchor then s!"/api/control/missions/{mid}/client-run" else "/api/control/client-inbox"
              discard <| postCoreWithRefresh ackPath ackReq
              deliveredCount := deliveredCount + 1
              changed := true
            | .error _ =>
              clientInboxBackoffRef.modify fun xs => (xs.filter (fun (k, _) => k != msgId)).push (msgId, nowSec + 15)
          | _, _ =>
            clientInboxBackoffRef.modify fun xs => (xs.filter (fun (k, _) => k != msgId)).push (msgId, nowSec + 30)
    return .ok (.obj #[
      ("delivered", JVal.nat deliveredCount),
      ("changed", .bool changed)
    ])

/-- Install post-settle inbox drain hook so queued follow-up turns start immediately after a local run settles,
    without using `initialize` inside `OrbLocald.Rpc` (preserving turbo-lean module caching). -/
def installPostSettleInboxSyncHook : IO Unit :=
  postSettleInboxSyncHookRef.set fun stRef args => do
    let seqBefore := (← stRef.get).sseSeq
    discard <| handleLocalInboxSync stRef args
    if (← stRef.get).sseSeq != seqBefore then
      notifySseWakeups

partial def clientInboxPollLoop (stRef : IO.Ref LocaldState) (beat : Nat := 0) : IO Unit := do
  IO.sleep 4000
  if (← OrbBin.PosixExt.pollTermTrap) != 0 then return ()
  try
    let seq0 := (← stRef.get).sseSeq
    discard <| handleLocalInboxSync stRef (.obj #[])
    if beat % 3 == 0 then
      discard <| handleLocalWakeupsSync stRef (.obj #[])
    if (← stRef.get).sseSeq != seq0 then
      notifySseWakeups
  catch _ =>
    pure ()
  clientInboxPollLoop stRef (beat + 1)

def startClientInboxWorker (stRef : IO.Ref LocaldState) : IO Unit := do
  installPostSettleInboxSyncHook
  discard <| IO.asTask (prio := .dedicated) (clientInboxPollLoop stRef 0)

def dispatchRpcCommand (stRef : IO.Ref LocaldState) (cmd : String) (args : JVal)
    (pendingIO? : Option PendingRequestIO := none) : IO (Except String JVal) := do
  let seqBefore := (← stRef.get).sseSeq
  let res ←
    if cmd == "local_wakeups_sync" then
      handleLocalWakeupsSync stRef args
    else if cmd == "local_inbox_sync" then
      handleLocalInboxSync stRef args
    else
      dispatchRpcCommandCore stRef cmd args pendingIO?
  if (← stRef.get).sseSeq != seqBefore then
    notifySseWakeups
  return res

/-- Escape a string safely as a JSON string literal (`"..."`) for JS embedding. -/
def jsStringLiteral (s : String) : String :=
  renderCompact (.str s)

/-- WebView initialization JavaScript injecting `window.__ORB_DESKTOP__` (with `__TAURI__` /
    `__TAURI_INTERNALS__` aliases) using captured `_fetch` / `_jsonStringify` closures (preventing
    `window.fetch` token theft) and zero-idle-poll SSE event streaming (`/__orb_events`). -/
def renderWebviewInitScript (rpcPort : UInt16) (launchToken : String) : String :=
  let urlLit := jsStringLiteral s!"http://127.0.0.1:{rpcPort}/__orb_rpc"
  let sseLit := jsStringLiteral s!"http://127.0.0.1:{rpcPort}/__orb_events"
  let tokLit := jsStringLiteral launchToken
  "(() => {\n" ++
  "  const _fetch = window.fetch.bind(window);\n" ++
  "  const _jsonStringify = JSON.stringify;\n" ++
  "  const _btoa = window.btoa.bind(window);\n" ++
  s!"  const ORB_LOCALD_URL = {urlLit};\n" ++
  s!"  const ORB_EVENTS_URL = {sseLit};\n" ++
  s!"  const ORB_TOKEN = {tokLit};\n" ++
  "  const listeners = new Map();\n" ++
  "  const channels = new Map();\n" ++
  "  const chanSeq = new Map();\n" ++
  "  let streamCtrl = null;\n" ++
  "  class Channel {\n" ++
  "    constructor() { this.onmessage = () => {}; }\n" ++
  "  }\n" ++
  "  function emitLocalEvent(name, payload) {\n" ++
  "    const set = listeners.get(name);\n" ++
  "    if (!set) return;\n" ++
  "    for (const fn of Array.from(set)) {\n" ++
  "      try { fn({ event: name, payload }); } catch {}\n" ++
  "    }\n" ++
  "  }\n" ++
  "  window.__ORB_EMIT__ = emitLocalEvent;\n" ++
  "  function dispatchSseItem(ev) {\n" ++
  "    if (!ev || typeof ev !== 'object') return;\n" ++
  "    if (typeof ev.event === 'string') emitLocalEvent(ev.event, ev.payload);\n" ++
  "    else if (typeof ev.token === 'number') {\n" ++
  "      if (typeof ev.seq === 'number') {\n" ++
  "        if (ev.seq <= (chanSeq.get(ev.token) || 0)) return;\n" ++
  "        chanSeq.set(ev.token, ev.seq);\n" ++
  "      }\n" ++
  "      channels.get(ev.token)?.onmessage(ev.payload);\n" ++
  "    }\n" ++
  "  }\n" ++
  "  function bytesToBase64(u8) {\n" ++
  "    let bin = '';\n" ++
  "    for (let i = 0; i < u8.length; i += 0x8000) {\n" ++
  "      bin += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));\n" ++
  "    }\n" ++
  "    return _btoa(bin);\n" ++
  "  }\n" ++
  "  async function drain(onlyTokens) {\n" ++
  "    const tokens = Array.isArray(onlyTokens) ? onlyTokens : Array.from(channels.keys());\n" ++
  "    if (!tokens.length) return;\n" ++
  "    for (let attempt = 0; attempt < 3; attempt++) {\n" ++
  "      try {\n" ++
  "        const r = await _fetch(ORB_LOCALD_URL, {\n" ++
  "          method: 'POST',\n" ++
  "          headers: { 'Content-Type': 'application/json', 'X-Orb-Token': ORB_TOKEN },\n" ++
  "          body: _jsonStringify({ command: '__orb_poll_events', args: { tokens } })\n" ++
  "        });\n" ++
  "        const b = await r.json();\n" ++
  "        if (Array.isArray(b.result)) {\n" ++
  "          for (const ev of b.result) dispatchSseItem(ev);\n" ++
  "        }\n" ++
  "        return;\n" ++
  "      } catch {\n" ++
  "        if (attempt + 1 < 3) await new Promise(res => setTimeout(res, 75 * (attempt + 1)));\n" ++
  "      }\n" ++
  "    }\n" ++
  "  }\n" ++
  "  function stopStream() {\n" ++
  "    if (streamCtrl) { streamCtrl.abort(); streamCtrl = null; }\n" ++
  "  }\n" ++
  "  function ensureStream() {\n" ++
  "    if (streamCtrl || (!channels.size && !listeners.size)) return;\n" ++
  "    const ctrl = new AbortController();\n" ++
  "    streamCtrl = ctrl;\n" ++
  "    (async () => {\n" ++
  "      while (!ctrl.signal.aborted && (channels.size || listeners.size)) {\n" ++
  "        try {\n" ++
  "          const r = await _fetch(ORB_EVENTS_URL, {\n" ++
  "            headers: { 'Accept': 'text/event-stream', 'X-Orb-Token': ORB_TOKEN },\n" ++
  "            signal: ctrl.signal\n" ++
  "          });\n" ++
  "          if (!r.ok || !r.body) throw new Error('sse');\n" ++
  "          if (channels.size) void drain();\n" ++
  "          const reader = r.body.getReader();\n" ++
  "          const dec = new TextDecoder();\n" ++
  "          let buf = '';\n" ++
  "          while (!ctrl.signal.aborted && (channels.size || listeners.size)) {\n" ++
  "            const { value, done } = await reader.read();\n" ++
  "            if (done) break;\n" ++
  "            buf += dec.decode(value, { stream: true });\n" ++
  "            let idx;\n" ++
  "            while ((idx = buf.indexOf('\\n\\n')) >= 0) {\n" ++
  "              const frame = buf.slice(0, idx);\n" ++
  "              buf = buf.slice(idx + 2);\n" ++
  "              for (const ln of frame.split('\\n')) {\n" ++
  "                if (ln.startsWith('data: ')) {\n" ++
  "                  const arr = JSON.parse(ln.slice(6));\n" ++
  "                  if (Array.isArray(arr)) for (const ev of arr) dispatchSseItem(ev);\n" ++
  "                }\n" ++
  "              }\n" ++
  "            }\n" ++
  "          }\n" ++
  "        } catch {\n" ++
  "          if (ctrl.signal.aborted || (!channels.size && !listeners.size)) break;\n" ++
  "          await new Promise(res => setTimeout(res, 1500));\n" ++
  "          if (!ctrl.signal.aborted && channels.size) await drain();\n" ++
  "        }\n" ++
  "      }\n" ++
  "      if (streamCtrl === ctrl) streamCtrl = null;\n" ++
  "    })();\n" ++
  "  }\n" ++
  "  async function invoke(command, args = {}, options = {}) {\n" ++
  "    let cleanArgs;\n" ++
  "    let boundChan = null;\n" ++
  "    if (args instanceof Uint8Array) {\n" ++
  "      cleanArgs = { __binaryBase64: bytesToBase64(args) };\n" ++
  "    } else if (args instanceof ArrayBuffer) {\n" ++
  "      cleanArgs = { __binaryBase64: bytesToBase64(new Uint8Array(args)) };\n" ++
  "    } else {\n" ++
  "      cleanArgs = { ...(args || {}) };\n" ++
  "      if (cleanArgs.onEvent instanceof Channel) {\n" ++
  "        boundChan = cleanArgs.onEvent;\n" ++
  "        delete cleanArgs.onEvent;\n" ++
  "      }\n" ++
  "    }\n" ++
  "    if (options && typeof options === 'object' && options.headers && typeof options.headers === 'object') {\n" ++
  "      cleanArgs.__headers = { ...options.headers };\n" ++
  "    }\n" ++
  "    if (command.endsWith('_unsubscribe') && typeof cleanArgs.token === 'number') {\n" ++
  "      channels.delete(cleanArgs.token);\n" ++
  "      chanSeq.delete(cleanArgs.token);\n" ++
  "      if (!channels.size && !listeners.size) stopStream();\n" ++
  "    }\n" ++
  "    let res = await (async () => {\n" ++
  "      for (let attempt = 0; ; attempt++) {\n" ++
  "        try {\n" ++
  "          return await _fetch(ORB_LOCALD_URL, {\n" ++
  "            method: 'POST',\n" ++
  "            headers: { 'Content-Type': 'application/json', 'X-Orb-Token': ORB_TOKEN },\n" ++
  "            body: _jsonStringify({ command, args: cleanArgs })\n" ++
  "          });\n" ++
  "        } catch (err) {\n" ++
  "          if (attempt >= 8) throw err;\n" ++
  "          await new Promise(r => setTimeout(r, 75));\n" ++
  "        }\n" ++
  "      }\n" ++
  "    })();\n" ++
  "    const body = await res.json();\n" ++
  "    if (!res.ok || body.error) throw new Error(body.error || `RPC ${command} failed`);\n" ++
  "    if (boundChan && typeof body.result === 'number') {\n" ++
  "      channels.set(body.result, boundChan);\n" ++
  "      void drain([body.result]);\n" ++
  "      ensureStream();\n" ++
  "    }\n" ++
  "    return body.result;\n" ++
  "  }\n" ++
  "  async function listen(name, handler) {\n" ++
  "    if (!listeners.has(name)) listeners.set(name, new Set());\n" ++
  "    listeners.get(name).add(handler);\n" ++
  "    ensureStream();\n" ++
  "    return () => {\n" ++
  "      listeners.get(name)?.delete(handler);\n" ++
  "      if (listeners.get(name)?.size === 0) listeners.delete(name);\n" ++
  "      if (!channels.size && !listeners.size) stopStream();\n" ++
  "    };\n" ++
  "  }\n" ++
  "  const desktop = {\n" ++
  "    core: { invoke, Channel },\n" ++
  "    event: { listen },\n" ++
  "    window: { getCurrentWindow: () => ({\n" ++
  "      innerSize: async () => { const s = window.devicePixelRatio || 1; return { width: Math.round(window.innerWidth * s), height: Math.round(window.innerHeight * s) }; },\n" ++
  "      scaleFactor: async () => window.devicePixelRatio || 1\n" ++
  "    }) },\n" ++
  "    webview: { getCurrentWebview: () => ({ label: 'main' }) }\n" ++
  "  };\n" ++
  "  window.__ORB_DESKTOP__ = desktop;\n" ++
  "  window.__TAURI_INTERNALS__ = { invoke };\n" ++
  "  window.__TAURI__ = desktop;\n" ++
  "})();\n"

export OrbNetLeaf.TlsHttp (ChunkedStreamState stepChunkedStream extractStreamingResponseHeadEx?
  extractStreamingResponseHead?)

def maxLocaldRpcBodyBytes : Nat := 37748736   -- 36 MiB (headroom for 24 MiB WAV base64)
def maxLocaldProxyBodyBytes : Nat := 67108864 -- 64 MiB (context/blob/file uploads & responses)

private def validateLocaldHeaders (hdrLines : List String) (maxBody : Nat) :
    Except String (Array (String × String) × Option Nat × Option String) := Id.run do
  let mut headers : Array (String × String) := #[]
  let mut seenContentLen : Option Nat := none
  let mut seenAuthorization := false
  let mut authBearer : Option String := none
  for ln in hdrLines do
    if !ln.isEmpty then
      let lnBytes := ln.toUTF8
      let b0 := if lnBytes.size > 0 then lnBytes.get! 0 else 0
      if b0 == 32 || b0 == 9 then
        return .error "obs_fold_header_rejected"
      if LeanSys.Http.hasHttpFieldControlByte ln then
        return .error "invalid_header_value"
      match ln.splitOn ":" with
      | [] | [_] =>
        return .error "malformed_header_line"
      | k :: rest =>
        if !LeanSys.Http.isHttpToken k then
          return .error "invalid_header_name"
        let kTrim := k.trimAscii.toString
        let vTrim := (String.intercalate ":" rest).trimAscii.toString
        headers := headers.push (kTrim, vTrim)
        if headers.size > 32 then
          return .error "too_many_headers"
        if LeanSys.Http.asciiEqIgnoreCase kTrim "transfer-encoding" then
          return .error "unsupported_transfer_encoding"
        else if LeanSys.Http.asciiEqIgnoreCase kTrim "content-length" then
          match LeanSys.Http.parseStrictContentLength? vTrim with
          | none =>
            return .error "invalid_content_length"
          | some parsedLen =>
            if parsedLen > maxBody then
              return .error "payload_too_large"
            if seenContentLen.isSome then
              return .error "conflicting_content_length"
            seenContentLen := some parsedLen
        else if LeanSys.Http.asciiEqIgnoreCase kTrim "authorization" then
          if seenAuthorization then
            return .error "duplicate_authorization"
          seenAuthorization := true
          if vTrim.startsWith "Bearer " then
            authBearer := some (vTrim.drop 7).trimAscii.toString
  return .ok (headers, seenContentLen, authBearer)

/-- Smuggling-safe RFC 9112 request framer for `orb-locald` supporting `36 MiB` RPC bodies,
    `64 MiB` `/__orb_tx/` proxy bodies, and returning `(req, remainder)` for HTTP/1.1 keep-alive. -/
def parseLocaldHttpRequestHead (raw : ByteArray) (isProxyPort : Bool := false) :
    Except String (String × String × String × Array (String × String) × Nat × Option String × Nat) := do
  let some bodyStart := LeanSys.Http.findHeaderEnd? raw
    | .error "missing_header_terminator"
  if bodyStart - 4 > LeanSys.Http.maxHttpHeaderBytes then
    .error "headers_too_large"
  let some headStr := String.fromUTF8? (raw.extract 0 (bodyStart - 4))
    | .error "invalid_utf8_headers"
  match headStr.splitOn "\r\n" with
  | [] => .error "empty_request_line"
  | reqLine :: hdrLines =>
    let parts := reqLine.trimAscii.toString.splitOn " "
    let (method, path, proto) ← match parts with
      | [m, p, v] => .ok (m.trimAscii.toString, p.trimAscii.toString, v.trimAscii.toString)
      | _ => .error "malformed_request_line"
    if method.isEmpty || !LeanSys.Http.isHttpToken method || !path.startsWith "/" then
      .error "malformed_request_line"
    if proto != "HTTP/1.1" && proto != "HTTP/1.0" then
      .error "unsupported_http_version"
    let maxBody :=
      if isProxyPort || path.startsWith "/__orb_tx/" then maxLocaldProxyBodyBytes
      else maxLocaldRpcBodyBytes
    let (headers, cl?, authBearer) ← validateLocaldHeaders hdrLines maxBody
    return (method, path, proto, headers, cl?.getD 0, authBearer, bodyStart)

def parseLocaldHttpRequestFrame (raw : ByteArray) (isProxyPort : Bool := false) :
    Except String (LeanSys.Http.HttpRequest × ByteArray) := do
  let (method, path, proto, headers, contentLen, authBearer, bodyStart) ← parseLocaldHttpRequestHead raw isProxyPort
  if raw.size - bodyStart < contentLen then
    .error "content_length_mismatch"
  let exact := raw.extract 0 (bodyStart + contentLen)
  let rem := if bodyStart + contentLen < raw.size then raw.extract (bodyStart + contentLen) raw.size else ByteArray.empty
  let rootSlice := LeanSys.Posix.ByteSlice.ofByteArray exact
  let some bodySlice := LeanSys.Posix.ByteSlice.subSlice? rootSlice bodyStart contentLen
    | .error "invalid_body_slice"
  return ({
    method := method
    path := path
    version := proto
    headers := headers
    contentLength := contentLen
    authBearer := authBearer
    bodySlice := bodySlice
  }, rem)

def readLocaldHttpRequestFromFd
    (fd : LeanSys.Posix.Fd)
    (carry : ByteArray := ByteArray.empty)
    (isProxyPort : Bool := false)
    (timeoutMs : UInt32 := 15000) :
    IO (Except String (LeanSys.Http.HttpRequest × ByteArray)) := do
  let tStart ← IO.monoNanosNow
  let budgetMs : Nat := Nat.max 50 timeoutMs.toNat
  let mut buf := carry
  while (LeanSys.Http.findHeaderEnd? buf).isNone do
    if buf.size > LeanSys.Http.maxHttpHeaderBytes + 4 then
      return .error "headers_too_large"
    let now ← IO.monoNanosNow
    let elapsedMs := (now - tStart) / 1000000
    if elapsedMs >= budgetMs then
      return .error (if buf.isEmpty then "empty_socket_read" else "request_timeout")
    let remMs : UInt32 := (budgetMs - elapsedMs).toUInt32
    match ← LeanSys.Posix.pollReadable fd remMs with
    | .error .eagain =>
      return .error (if buf.isEmpty then "empty_socket_read" else "request_timeout")
    | .error _ =>
      return .error "socket_poll_error"
    | .ok () =>
      let chunk ← LeanSys.Posix.readStreamChunk fd 16384
      if chunk.isEmpty then
        return .error (if buf.isEmpty then "empty_socket_read" else "missing_header_terminator")
      buf := if buf.isEmpty then chunk else buf ++ chunk
  let (_, _, _, _, expectedBody, _, bodyStart) ← match parseLocaldHttpRequestHead buf isProxyPort with
    | .ok tup => pure tup
    | .error e => return .error e
  let bodyBudgetMs : Nat := if expectedBody > 4194304 then Nat.max budgetMs 60000 else budgetMs
  while buf.size - bodyStart < expectedBody do
    let now ← IO.monoNanosNow
    let elapsedMs := (now - tStart) / 1000000
    if elapsedMs >= bodyBudgetMs then
      return .error "request_timeout"
    let remMs : UInt32 := (bodyBudgetMs - elapsedMs).toUInt32
    match ← LeanSys.Posix.pollReadable fd remMs with
    | .error .eagain =>
      return .error "request_timeout"
    | .error _ =>
      return .error "socket_poll_error"
    | .ok () =>
      let missing := expectedBody - (buf.size - bodyStart)
      let chunk ← LeanSys.Posix.readStreamChunk fd (Nat.min missing 65536)
      if chunk.isEmpty then
        return .error "content_length_mismatch"
      buf := buf ++ chunk
  return parseLocaldHttpRequestFrame buf isProxyPort

def streamLocalEventsSse (stRef : IO.Ref LocaldState) (clientFd : LeanSys.Posix.Fd) (origin? : Option String) : IO Unit := do
  let corsHdr :=
    match origin? with
    | none => ""
    | some raw =>
      let o := raw.trimAscii.toString
      if !o.isEmpty && isAllowedLocaldOrigin (some o) then
        s!"Access-Control-Allow-Origin: {o}\r\nVary: Origin\r\n"
      else ""
  let head :=
    "HTTP/1.1 200 OK\r\n" ++
    corsHdr ++
    "Content-Type: text/event-stream\r\n" ++
    "Cache-Control: no-cache\r\n" ++
    "Connection: close\r\n\r\n: ready\n\n"
  let sid ← stRef.modifyGet LocaldState.registerSseSubscriber
  let wakePipe? ← OrbBin.PosixExt.createWakePipe
  try
    if let some (_, wfd) := wakePipe? then
      sseWakeFds.atomically do
        modify (·.push (sid, wfd))
    match ← LeanSys.Posix.writeAll clientFd head.toUTF8 false with
    | .error _ => return ()
    | .ok _ =>
      let mut alive := true
      let mut idleSecs : Nat := 0
      while alive do
        if (← OrbBin.PosixExt.pollTermTrap) != 0 then
          alive := false
        else
          let evs ← stRef.modifyGet (·.drainSseSubscriber sid)
          if !evs.isEmpty then
            idleSecs := 0
            let frame := "data: " ++ renderCompact (.arr evs) ++ "\n\n"
            match ← LeanSys.Posix.writeAll clientFd frame.toUTF8 false with
            | .ok _ => pure ()
            | .error _ => alive := false
          else
            match wakePipe? with
            | some (rfd, _) =>
              match ← LeanSys.Posix.pollFdSet #[clientFd, rfd] 1000 0 with
              | .ok ready =>
                if ready.isEmpty then
                  idleSecs := idleSecs + 1
                  if idleSecs ≥ 15 then
                    idleSecs := 0
                    match ← LeanSys.Posix.writeAll clientFd ": keepalive\n\n".toUTF8 false with
                    | .ok _ => pure ()
                    | .error _ => alive := false
                else
                  if ready.contains 1 then
                    discard <| LeanSys.Posix.readStreamChunk rfd 64
                  if ready.contains 0 then
                    let chunk ← LeanSys.Posix.readStreamChunk clientFd 64
                    if chunk.isEmpty then alive := false
              | .error .eagain =>
                idleSecs := idleSecs + 1
                if idleSecs ≥ 15 then
                  idleSecs := 0
                  match ← LeanSys.Posix.writeAll clientFd ": keepalive\n\n".toUTF8 false with
                  | .ok _ => pure ()
                  | .error _ => alive := false
              | .error _ =>
                alive := false
            | none =>
              match ← LeanSys.Posix.pollReadable clientFd 250 with
              | .ok () =>
                let chunk ← LeanSys.Posix.readStreamChunk clientFd 64
                if chunk.isEmpty then alive := false
              | .error .eagain =>
                idleSecs := idleSecs + 1
                if idleSecs ≥ 60 then
                  idleSecs := 0
                  match ← LeanSys.Posix.writeAll clientFd ": keepalive\n\n".toUTF8 false with
                  | .ok _ => pure ()
                  | .error _ => alive := false
              | .error _ =>
                alive := false
  finally
    if let some (rfd, wfd) := wakePipe? then
      sseWakeFds.atomically do
        modify (·.filter fun (id, _) => id != sid)
        discard <| LeanSys.Posix.closeFd wfd
        discard <| LeanSys.Posix.closeFd rfd
    stRef.modify (·.unregisterSseSubscriber sid)

end OrbLocald.Rpc
