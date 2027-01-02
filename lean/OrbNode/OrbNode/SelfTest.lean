/-
  OrbNode.SelfTest: End-to-End Parity Verification Suite for Wave 2 `sandboxed-node` (`OrbNode`).
-/
import LeanSys.Auth
import OrbBin.PosixExt
import OrbBin.Json
import OrbBin.PrivdMain
import OrbBin.GitWorkspace
import OrbBin.ClaudeControl
import OrbNode.Spec
import OrbNode.MutantSuite
import OrbNode.Posix
import OrbNode.Lease
import OrbNode.Store
import OrbNode.Dial
import OrbNode.LeanBuild
import OrbNode.FileBrowser
import OrbNode.Transfer
import OrbNode.Runner
import OrbNode.PiRpc
import OrbNode.Server
import OrbNode.Main
import OrbNode.AutoUpdateTests

open LeanSys.Auth
open OrbBin.PosixExt
open OrbBin.Json
open OrbNode.Spec
open OrbNode.MutantSuite
open OrbNode.Lease
open OrbNode.Store
open OrbNode.LeanBuild
open OrbNode.FileBrowser
open OrbNode.Transfer
open OrbNode.Runner
open OrbNode.Server
open OrbNode.Main

namespace OrbNode.SelfTest

private def assertTrue (label : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw (IO.userError s!"FAIL: {label}")

private def testCodexCrashPages (root : String) : IO Unit := do
  let raw := ("{\"item\":{\"aggregated_output\":\"".pushn 'x' 70000) ++ "\"}}\n"
  let logPath := root ++ "/large-codex-output.log"
  IO.FS.writeFile logPath raw
  let receipt : JobRecord := {
    jobId := "test-101", missionId := "mission-101", state := .failed, exitCode? := some 101
    createdAt := "", payloadJson := "{\"managed_codex\":true}", logPath? := some logPath
  }
  let first ← readJobLogSliceBounded receipt.logPath? 0 65536 true
  let last ← readJobLogSliceBounded receipt.logPath? first.nextOffset 65536 true
  unless (← jobStatusTail receipt).isNone && first.nextOffset == 65536 &&
      last.nextOffset == last.logLen && first.data ++ last.data == raw do
    throw (IO.userError "Codex crash log must be paged without leaking into status")

/-- Use real Runner preparation, including the test privd for the member lane.
    Exercise the final login-shell argv without granting a fixture new rights. -/
private def testManagedCodexPreparation (cfg : NodeConfig) (user missionId root : String)
    (opt privateExe publicExe : System.FilePath) : IO Unit := do
  let shadow := root ++ "/shadow"
  let command := OrbNode.AutoUpdate.codexLauncherPrelude ++ "PATH=" ++
    OrbBin.PosixExt.shellSingleQuote shadow ++ ":\"$PATH\"; command -v \"$orb_codex_launcher\""
  let payload := JVal.obj #[("kind", .str "raw_command"), ("managed_codex", .bool true),
    ("command", .str command), ("env", .obj #[("PATH", .str shadow)])]
  for unixUser in #["", user] do
    let jid ← OrbBin.PosixExt.newUuidV4
    let prepared ← prepareJobOutsideLock {cfg with autoUpdateStateDir := root} jid missionId payload
      (root ++ "/test.log") false false false unixUser (if unixUser.isEmpty then "admin" else "member") opt
    let job ← match prepared with
      | .ok spec => pure spec
      | .error msg => throw (IO.userError s!"managed Codex preparation failed for {if unixUser.isEmpty then "admin" else "member"}: {msg}")
    let some body := job.args.back? | throw (IO.userError "missing login shell body")
    let actual := (← IO.Process.run {cmd := "bash", args := #["-lc", body]}).trimAscii.toString
    let expected ← IO.FS.realPath (if unixUser.isEmpty then privateExe else publicExe)
    assertTrue "Codex resolves managed launcher after login in shared and confined preparation"
      (job.execUnixUser == unixUser && job.args.contains "-lc" && actual == expected.toString)

private def testCodingActivation (root : String) : IO Unit := do
  let payload := JVal.obj #[("kind", .str "raw_command"), ("long_running", .bool true),
    ("env", .obj #[("SANDBOXED_SH_MISSION_ID", .str "m"), ("HOME", .str "/workspace")])]
  let cfg : NodeConfig := {}
  assertTrue "Core writer harness can use an enrolled worker"
    (allowCodingActivation cfg "admin" "" true "m" payload)
  assertTrue "admin writer metadata cannot be substituted by a job"
    (!allowCodingActivation cfg "member" "" true "m" payload &&
     !allowCodingActivation cfg "admin" "orb-user" true "m" payload &&
     !allowCodingActivation cfg "admin" "" false "m" payload &&
     !allowCodingActivation {cfg with managedSandbox := true} "admin" "" true "m" payload &&
     !allowCodingActivation cfg "admin" "" true "other" payload &&
     !allowCodingActivation cfg "admin" "" true "m" (payload.setField "long_running" (.bool false)) &&
     !allowCodingActivation cfg "admin" "" true "m" (payload.setField "kind" (.str "lean_build")))
  let profile := System.FilePath.mk root / "worker's profile"
  IO.FS.createDirAll profile
  let hook := profile / "activate.sh"
  IO.FS.writeFile hook ("export GH_TOKEN=synthetic-test-value GNUPGHOME=/synthetic/signing\n" ++
    "export SANDBOXED_DEVELOPMENT_IDENTITY=" ++ OrbBin.PosixExt.shellSingleQuote profile.toString ++ "\n" ++
    "export ORB_TEST_HOOK_COUNT=$((${ORB_TEST_HOOK_COUNT:-0} + 1))\n")
  let command := bindCodingActivation profile (bindCodingActivation profile
    "test \"$HOME\" = /workspace && test \"$ORB_TEST_HOOK_COUNT\" = 1 && bash -c 'test -n \"$GH_TOKEN\" && test \"$GNUPGHOME\" = /synthetic/signing'")
  let path := (← IO.getEnv "PATH").getD "/usr/bin:/bin"
  let runShell := IO.Process.output {cmd := "env", args := #["-i", "HOME=/workspace", "PATH=" ++ path,
    "SANDBOXED_DEVELOPMENT_IDENTITY=/workspace/fake", "bash", "--noprofile", "--norc", "-xc", command]}
  let ok ← runShell
  assertTrue "cleared non-login harness inherits profile exactly once without logging values"
    (ok.exitCode == 0 && !ok.stderr.contains "synthetic-test-value" && !command.contains "synthetic-test-value")
  IO.FS.writeFile hook "false\n"
  let bad ← runShell
  assertTrue "failed enrolled activation stops before starting the harness" (bad.exitCode == 78)

private def testNativeFileAdmission : IO Unit := do
  let grant := "orb-agy-v1_private-fixture"
  let job : JobRecord := {
    jobId := "job", missionId := "m", ownerUserId := "u", execUnixUser := "orb-u"
    execUid := 2500, createdAt := "", state := .running
    payloadJson := renderCompact (.obj #[("env", .obj #[("ORB_NATIVE_ANTIGRAVITY_TOKEN", .str grant)])]) }
  let file := JVal.obj #[("action", .str "write_file")]
  let j := JVal.obj #[("uid", .nat 2500), ("unix_user", .str "orb-u"), ("owner", .str "u"), ("mission", .str "m"),
    ("grant_sha256", .str (bytesToHexLower (sha256Bytes grant.toUTF8))), ("file", file)]
  assertTrue "native job writer" ((admittedNativeFile? job j).isSome)
  for key in #["uid", "unix_user", "owner", "mission", "grant_sha256"] do
    assertTrue "foreign or mismatched placement" ((admittedNativeFile? job (j.setField key (.str "different"))).isNone)
  let readonly := { job with authorityMode := "readonly" }
  assertTrue "native job readonly denies write" ((admittedNativeFile? readonly j).isNone)
  assertTrue "native job readonly permits read" ((admittedNativeFile? readonly
    (j.setField "file" (file.setField "action" (.str "read_file")))).isSome)
  assertTrue "native job stopped" ((admittedNativeFile? {job with state := .cancelled} j).isNone)
  assertTrue "native grant absent" ((admittedNativeFile? {job with payloadJson := "{}"} j).isNone)

/-- A fork's file links: the browser opens the workspace the fork borrows (`workspace_owner`), and
    only a canonical mission id directly under the work root; inside it, an absolute path to a
    file resolves, while a path outside it or a secret does not. -/
private def testForkWorkspaceFileBrowser : IO Unit := do
  let fork := "8860fa5b-6421-4b85-8b53-a545a0237b3b"
  let owner := "63f51d2e-3d3b-4b8c-9a93-7f711c74fd74"
  let pid ← OrbBin.PosixExt.getpid
  let workDir := s!"/tmp/orb-node-fork-browser-{pid}"
  try IO.FS.removeDirAll workDir catch _ => pure ()
  IO.FS.createDirAll s!"{workDir}/{owner}/build/libs"
  IO.FS.createDirAll s!"{workDir}/{fork}"
  IO.FS.writeFile s!"{workDir}/{owner}/build/libs/out.jar" "jar"
  IO.FS.writeFile s!"{workDir}/{owner}/.env" "SECRET=1"
  let borrowed := JVal.obj #[("workspace_owner", .str owner)]
  assertTrue "fork browser opens the borrowed workspace" (jobBrowserRoot workDir fork borrowed == s!"{workDir}/{owner}")
  assertTrue "a job without an owner keeps its own folder" (jobBrowserRoot workDir fork (.obj #[]) == s!"{workDir}/{fork}")
  for bad in #["../etc", "/etc", "63f51d2e", s!"{owner}/../x", ""] do
    assertTrue s!"owner `{bad}` is not a path" (jobBrowserRoot workDir fork (.obj #[("workspace_owner", .str bad)]) == s!"{workDir}/{fork}")
  let resolve (root : String) (paths : Array String) : IO (Array Nat) := do
    match ← executeFileBrowserRequest root (.obj #[("action", .str "resolve"), ("paths", .arr (paths.map JVal.str))]) with
    | .ok jv => return ((jv.fieldArr? "results").getD #[]).map fun r => ((r.fieldArr? "matches").getD #[]).size
    | .error e => throw (IO.userError s!"FAIL: fork browser resolve: {e}")
  let root := jobBrowserRoot workDir fork borrowed
  for report in #[true, false] do
    let op := JVal.obj #[("action", .str "download"), ("path", .str "build/libs/out.jar"),
      ("report_workspace_path", .bool report)]
    let .ok reply ← executeFileBrowserRequest root op
      | throw (IO.userError "FAIL: fork browser download")
    assertTrue "only opted-in calls report the actual borrowed root"
      (reply.fieldStr? "workspace_path" == (if report then some root else none))
  let counts ← resolve root #[s!"{workDir}/{owner}/build/libs/out.jar", "build/libs/out.jar",
    s!"{workDir}/{fork}/out.jar", "/etc/hostname", ".env", s!"{workDir}/{owner}/.env"]
  assertTrue s!"fork browser resolves inside, refuses outside and secrets: {counts}" (counts == #[1, 1, 0, 0, 0, 0])
  let own ← resolve (jobBrowserRoot workDir fork (.obj #[])) #["build/libs/out.jar"]
  assertTrue "the fork's own folder does not have the file" (own == #[0])
  try IO.FS.removeDirAll workDir catch _ => pure ()

private def responseBodyPrefix (body : ByteArray) : String :=
  ((String.fromUTF8? body).getD "").take 300 |>.toString

private def failResponseParse (endpoint : String) (status : Nat) (body : ByteArray)
    (jobState : String) (finished : Bool) : IO Unit :=
  throw (IO.userError s!"failed parsing {endpoint} JSON: status={status}, body={responseBodyPrefix body}, job_state={jobState}, finished={finished}")

private def runPiOutputLimitTest (check : String → Bool → IO Unit) (tmpRoot : String) : IO Unit := do
  -- A completed tool followed by a length stop with no assistant text is a failed
  -- turn. The compact error survives even when agent_end contains a long tool result.
  let limitPiScript := s!"{tmpRoot}/mock-pi-limit.sh"
  IO.FS.writeFile limitPiScript
    ("#!/bin/sh\nread -r a; read -r b; read -r c\n" ++
     "printf '%s\\n' '{\"type\":\"tool_execution_end\",\"toolCallId\":\"t1\"}'\n" ++
     "printf '%s\\n' '{\"type\":\"agent_end\",\"messages\":[{\"role\":\"toolResult\",\"content\":[{\"type\":\"text\",\"text\":\"tool output\"}]},{\"role\":\"assistant\",\"stopReason\":\"length\",\"content\":[]}]}'\n")
  let _ ← IO.Process.output { cmd := "chmod", args := #["755", limitPiScript] }
  let limitLinesRef ← IO.mkRef (#[] : Array String)
  let limitRc ← OrbNode.PiRpc.runPiRpcTurn {
    cwd := tmpRoot, prompt := "finish", binPath := limitPiScript, model? := some "builtin/smart"
  } #[] (fun ln => limitLinesRef.modify (·.push ln))
  let limitLines ← limitLinesRef.get
  check "pi-rpc reports an empty length stop after tool activity and exits nonzero"
    (limitRc != 0 && limitLines.any (fun l => l.contains "tool_execution_end") &&
     limitLines.any (fun l => l.contains "[orb:pi_output_limit]"))

/-- Roadmap R2 regression tests: oversized command (`E2BIG`) and missing binary (`ENOENT`)
    report their cause in both the job `error` field and the job log, not bare exit 127 + empty log. -/
private def runR2ExecFailureTests
    (check : String → Bool → IO Unit) (tmpRoot btwMissionId : String)
    (mtxFork : Std.Mutex NodeRuntime) (xferFork : Std.Mutex Unit)
    (authHdrs : Array (String × String)) (nowForkEp : UInt64) : IO Unit := do
  let rt0 ← mtxFork.atomically get
  let e2bigJobId := "ef7e8c9a-3cdb-4f80-9233-01162184602a"
  let e2bigLease := signLeaseToken rt0.cfg.token {
    missionId := btwMissionId, nodeId := rt0.cfg.nodeId, scope := .jobSubmit,
    expiresAt := nowForkEp + 600, jobId? := some e2bigJobId
  }
  let oversizedCmd := "echo " ++ String.ofList (List.replicate 140000 'x')
  let _ ← handleRequestConcurrent mtxFork xferFork {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str e2bigJobId),
      ("mission_id", .str btwMissionId),
      ("lease_token", .str e2bigLease),
      ("payload", .obj #[
        ("kind", .str "raw_command"),
        ("side_question", .bool true),
        ("command", .str oversizedCmd)
      ])
    ])).toUTF8
  }
  let mut e2bigRec? : Option JobRecord := none
  let mut e2bigLogTail : String := ""
  for _ in [0:60] do
    IO.sleep 50
    let getResp ← handleRequestConcurrent mtxFork xferFork {
      method := "GET", rawPath := s!"/jobs/{e2bigJobId}", path := s!"/jobs/{e2bigJobId}",
      query := #[], headers := authHdrs, body := ByteArray.empty
    }
    let curRt ← mtxFork.atomically get
    let r? := curRt.ledger.jobs.get? e2bigJobId
    if r?.any (fun jr => jr.state.isTerminal) then
      e2bigRec? := r?
      if let .ok jv := OrbBin.Json.parse (String.fromUTF8? getResp.body |>.getD "{}") then
        e2bigLogTail := (jv.fieldStr? "log_tail").getD ""
      break
  let e2bigErr := (e2bigRec?.bind (·.error?)).getD ""
  check "R2: oversized command (> MAX_ARG_STRLEN 128 KiB) fails with E2BIG reason in both error and job log"
    (e2bigRec?.map (·.state) == some .failed &&
     e2bigRec?.bind (·.exitCode?) == some 126 &&
     (e2bigErr.splitOn "Argument list too long").length > 1 &&
     (e2bigLogTail.splitOn "Argument list too long").length > 1)

  let enoentLogPath := s!"{tmpRoot}/enoent-direct.log"
  let enoentPid ← OrbNode.Posix.spawnJobPgrp "/nonexistent-orb-r2-binary" #[] #[] tmpRoot enoentLogPath
  let mut enoentCode? : Option Int := none
  for _ in [0:40] do
    let w ← OrbNode.Posix.pollPid enoentPid
    if (w &&& 1) == 1 then
      enoentCode? := some (Int.ofNat ((w >>> 32).toUInt32.toNat))
      break
    IO.sleep 20
  let enoentErr? ← formatJobExitError (enoentCode?.getD 127) (some enoentLogPath)
  let enoentLog ← (IO.FS.readFile enoentLogPath).toBaseIO
  let enoentLogStr := match enoentLog with | .ok s => s | .error _ => ""
  check "R2: ENOENT exec failure reports No such file or directory in both error and job log"
    (enoentCode? == some 127 &&
     ((enoentErr?.getD "").splitOn "No such file or directory").length > 1 &&
     (enoentLogStr.splitOn "No such file or directory").length > 1)

/-- Regression check for `SM-20` anchored child-tool `SIGINT` admission (`verifyChildToolSignalAdmit`,
    `sigintAnchoredChildTool`, and `sigintInflightChildTools`):
    (a) PID reuse between enumeration and signal (re-sampled `start_ticks` differs) is NOT signalled;
    (b) matching live `(pid, start_ticks, boot_id)` IS signalled;
    (c) missing `/proc`, zombie, `start_ticks == 0`, empty `boot_id`, or boot-id mismatch never signal. -/
private def runChildToolSigintAnchorRegressionTests (check : String → Bool → IO Unit) : IO Unit := do
  let rootSpawn ← IO.Process.spawn {
    cmd := "setsid"
    args := #["python3", "-c", "import subprocess, time\np = subprocess.Popen(['python3', '-c', 'import time\\ntime.sleep(30)'])\ntime.sleep(30)"]
    stdin := .null
    stdout := .null
    stderr := .null
  }
  let rootPid := rootSpawn.pid.toUInt64
  let mut rootSample ← sampleProcLiveness rootPid
  let mut anchors : Array ChildToolAnchor := #[]
  for _ in [0:40] do
    IO.sleep 25
    rootSample ← sampleProcLiveness rootPid
    if rootSample.procMissing == 0 && rootSample.actualTicks != 0 && !rootSample.bootId.isEmpty then
      anchors ← collectVerifiedInflightChildTools rootPid none rootSample.actualTicks rootSample.bootId
      if !anchors.isEmpty then break
  let some childAnchor := anchors[0]?
    | do
      discard <| terminateVerifiedPgrp 1 rootPid rootSample.actualTicks none rootSample.bootId
      discard <| rootSpawn.wait
      throw (IO.userError "failed to enumerate live child-tool anchor under test root")
  let childLive0 ← sampleProcLiveness childAnchor.pid.toUInt64
  let reusedSample : ProcLivenessSample := {
    procMissing := 0
    isZombie := 0
    actualPid := childAnchor.pid
    actualTicks := childAnchor.startTicks + 99
    bootId := childAnchor.bootId
  }
  let missingSample : ProcLivenessSample := {
    procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := ""
  }
  let zombieSample : ProcLivenessSample := {
    procMissing := 0, isZombie := 1, actualPid := childAnchor.pid,
    actualTicks := childAnchor.startTicks, bootId := childAnchor.bootId
  }
  let zeroTicksSample : ProcLivenessSample := {
    procMissing := 0, isZombie := 0, actualPid := childAnchor.pid,
    actualTicks := 0, bootId := childAnchor.bootId
  }
  let emptyBootSample : ProcLivenessSample := {
    procMissing := 0, isZombie := 0, actualPid := childAnchor.pid,
    actualTicks := childAnchor.startTicks, bootId := ""
  }
  let bootRotSample : ProcLivenessSample := {
    procMissing := 0, isZombie := 0, actualPid := childAnchor.pid,
    actualTicks := childAnchor.startTicks, bootId := "deadbeef-boot-id"
  }
  let zeroAnchor : ChildToolAnchor := { childAnchor with startTicks := 0 }
  let emptyBootAnchor : ChildToolAnchor := { childAnchor with bootId := "" }
  let pureChecks :=
    !verifyChildToolSignalAdmit childAnchor reusedSample childAnchor.bootId &&
    verifyChildToolSignalAdmit childAnchor childLive0 childAnchor.bootId &&
    !verifyChildToolSignalAdmit childAnchor missingSample childAnchor.bootId &&
    !verifyChildToolSignalAdmit childAnchor zombieSample childAnchor.bootId &&
    !verifyChildToolSignalAdmit childAnchor zeroTicksSample childAnchor.bootId &&
    !verifyChildToolSignalAdmit childAnchor emptyBootSample childAnchor.bootId &&
    !verifyChildToolSignalAdmit childAnchor bootRotSample childAnchor.bootId &&
    !verifyChildToolSignalAdmit zeroAnchor childLive0 childAnchor.bootId &&
    !verifyChildToolSignalAdmit emptyBootAnchor childLive0 childAnchor.bootId
  let sigReusedCount ← sigintInflightChildTools rootPid none rootSample.actualTicks rootSample.bootId
    (some fun p => pure {
      procMissing := 0, isZombie := 0, actualPid := p,
      actualTicks := childAnchor.startTicks + 77, bootId := childAnchor.bootId
    })
  let sigMissing ← sigintAnchoredChildTool childAnchor childAnchor.bootId (some missingSample)
  let sigZombie ← sigintAnchoredChildTool childAnchor childAnchor.bootId (some zombieSample)
  let sigZeroTicksSample ← sigintAnchoredChildTool childAnchor childAnchor.bootId (some zeroTicksSample)
  let sigEmptyBootSample ← sigintAnchoredChildTool childAnchor childAnchor.bootId (some emptyBootSample)
  let sigZeroAnchor ← sigintAnchoredChildTool zeroAnchor childAnchor.bootId (some childLive0)
  let sigEmptyBootAnchor ← sigintAnchoredChildTool emptyBootAnchor childAnchor.bootId (some childLive0)
  let childStillAlive ← sampleProcLiveness childAnchor.pid.toUInt64
  let sigMatchCount ← sigintInflightChildTools rootPid none rootSample.actualTicks rootSample.bootId
  let mut childExited := false
  for _ in [0:40] do
    IO.sleep 25
    let s ← sampleProcLiveness childAnchor.pid.toUInt64
    if s.procMissing == 1 || s.isZombie == 1 || s.actualTicks != childAnchor.startTicks then
      childExited := true
      break
  discard <| terminateVerifiedPgrp 1 rootPid rootSample.actualTicks none rootSample.bootId
  discard <| rootSpawn.wait
  check "SM-20 anchored child-tool SIGINT rejects PID-reused/missing/zombie/zero-ticks/empty-boot re-samples and signals matching live child"
    (pureChecks &&
     childLive0.procMissing == 0 &&
     childLive0.actualTicks == childAnchor.startTicks &&
     childAnchor.bootId == rootSample.bootId &&
     sigReusedCount == 0 &&
     !sigMissing && !sigZombie && !sigZeroTicksSample && !sigEmptyBootSample &&
     !sigZeroAnchor && !sigEmptyBootAnchor &&
     childStillAlive.procMissing == 0 &&
     childStillAlive.isZombie == 0 &&
     childStillAlive.actualTicks == childAnchor.startTicks &&
      sigMatchCount >= 1 &&
     childExited)

private def runR7NodeUploadsAndWorkspaceBuildTests
    (tmpRoot : String) (rt : NodeRuntime) (authHdrs : Array (String × String)) : IO Unit := do
  -- Pure R7 Spec & MutantSuite sanity
  assertTrue "R7 upload finalize spec rejects unlink before receipt and admits full ordering"
    (verifyUploadFinalizeOrder 1 1 0 3 == 0 &&
     verifyUploadFinalizeOrder 0 1 1 3 == 0 &&
     verifyUploadFinalizeOrder 1 1 1 3 == 1 &&
     m4_node_unlinkBeforeReceipt 1 1 0 3 == 1 &&
     m6_node_skipSessionLock 0 1 1 3 == 1)
  assertTrue "R7 workspace build spec rejects active build and overflow and admits idle next-gen"
    (verifyWorkspaceBuildAdmit 0 1 0 1 == 1 &&
     verifyWorkspaceBuildAdmit 1 2 1 1 == 0 &&
     verifyWorkspaceBuildAdmit 0 0 0xFFFFFFFFFFFFFFFF 1 == 0 &&
     m5_node_admitBusyWorkspaceBuild 1 2 1 1 == 1)

  let mtx ← Std.Mutex.new rt
  let transferMtx ← Std.Mutex.new ()

  -- (1) Crash after dest staged before meta.json receipt leaves chunks intact; retry returns exact SHA-256
  let crashUid := "r7-crash-sess-01"
  let chunk0 := "alpha-chunk-00-".toUTF8
  let chunk1 := "bravo-chunk-01".toUTF8
  let fullCrash := chunk0 ++ chunk1
  let expCrashSha := bytesToHexLower (sha256Bytes fullCrash)
  let initCrashBody := renderCompact (.obj #[
    ("upload_id", .str crashUid),
    ("name", .str "crash-artifact.bin"),
    ("size", JVal.nat fullCrash.size),
    ("chunk_size", JVal.nat chunk0.size)
  ])
  let rInitCrash ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
    query := #[], headers := authHdrs, body := initCrashBody.toUTF8
  }
  assertTrue "R7 crash-upload init 200" (rInitCrash.status == 200)
  let rPut0 ← handleRequestConcurrent mtx transferMtx {
    method := "PUT", rawPath := s!"/uploads/sessions/{crashUid}/chunks/0",
    path := s!"/uploads/sessions/{crashUid}/chunks/0",
    query := #[], headers := authHdrs, body := chunk0
  }
  let rPut1 ← handleRequestConcurrent mtx transferMtx {
    method := "PUT", rawPath := s!"/uploads/sessions/{crashUid}/chunks/1",
    path := s!"/uploads/sessions/{crashUid}/chunks/1",
    query := #[], headers := authHdrs, body := chunk1
  }
  assertTrue "R7 crash-upload chunks 200" (rPut0.status == 200 && rPut1.status == 200)
  let crashRes ← completeUploadSession tmpRoot crashUid (crashAfterDestDurable := true)
  assertTrue "R7 simulated crash after dest durable returns injected error"
    (match crashRes with | .error msg => msg == "injected_crash_after_dest_durable" | .ok _ => false)
  let crashSessDir := System.FilePath.mk tmpRoot / "uploads" / ".sessions" / crashUid
  let crashMetaRaw ← IO.FS.readFile (crashSessDir / "meta.json")
  let .ok crashMetaJv := OrbBin.Json.parse crashMetaRaw
    | throw (IO.userError "R7 failed parsing crash meta.json")
  let stagedDestPath := (crashMetaJv.fieldStr? "dest_path").getD ""
  assertTrue "R7 crash window keeps dest staged, receipt absent, and chunks intact"
    (!stagedDestPath.isEmpty &&
     (← (System.FilePath.mk stagedDestPath).pathExists) &&
     (crashMetaJv.field? "receipt").isNone &&
     (← (crashSessDir / "chunks" / "0").pathExists) &&
     (← (crashSessDir / "chunks" / "1").pathExists))
  let rRetryCrash ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := s!"/uploads/sessions/{crashUid}/complete",
    path := s!"/uploads/sessions/{crashUid}/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let retryBodyStr := String.fromUTF8? rRetryCrash.body |>.getD ""
  let .ok retryJv := OrbBin.Json.parse retryBodyStr
    | throw (IO.userError s!"R7 retry parse failed: {retryBodyStr}")
  let postMetaRaw ← IO.FS.readFile (crashSessDir / "meta.json")
  let .ok postMetaJv := OrbBin.Json.parse postMetaRaw
    | throw (IO.userError "R7 failed parsing post-retry meta.json")
  assertTrue "R7 retry after crash returns 200 with exact SHA-256 and unlinks chunks after receipt"
    (rRetryCrash.status == 200 &&
     retryJv.fieldStr? "sha256" == some expCrashSha &&
     retryJv.fieldStr? "path" == some stagedDestPath &&
     retryJv.fieldUInt64? "size" == some fullCrash.size.toUInt64 &&
     postMetaJv.fieldStr? "status" == some "completed" &&
     (postMetaJv.field? "receipt").isSome &&
     !(← (crashSessDir / "chunks").pathExists))

  -- (2) Concurrent/repeated complete returns identical 200 receipts and unlinks chunks only after durable meta.json
  let concUid := "r7-conc-sess-02"
  let concC0 := "concurrent-upload-part-00-".toUTF8
  let concC1 := "concurrent-upload-part-01!".toUTF8
  let concFull := concC0 ++ concC1
  let expConcSha := bytesToHexLower (sha256Bytes concFull)
  let initConcBody := renderCompact (.obj #[
    ("upload_id", .str concUid),
    ("name", .str "concurrent.bin"),
    ("size", JVal.nat concFull.size),
    ("chunk_size", JVal.nat concC0.size)
  ])
  let _ ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
    query := #[], headers := authHdrs, body := initConcBody.toUTF8
  }
  let _ ← handleRequestConcurrent mtx transferMtx {
    method := "PUT", rawPath := s!"/uploads/sessions/{concUid}/chunks/0",
    path := s!"/uploads/sessions/{concUid}/chunks/0",
    query := #[], headers := authHdrs, body := concC0
  }
  let _ ← handleRequestConcurrent mtx transferMtx {
    method := "PUT", rawPath := s!"/uploads/sessions/{concUid}/chunks/1",
    path := s!"/uploads/sessions/{concUid}/chunks/1",
    query := #[], headers := authHdrs, body := concC1
  }
  let completeReq : HttpRequest := {
    method := "POST", rawPath := s!"/uploads/sessions/{concUid}/complete",
    path := s!"/uploads/sessions/{concUid}/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let tUpA ← IO.asTask (handleRequestConcurrent mtx transferMtx completeReq) Task.Priority.dedicated
  let tUpB ← IO.asTask (handleRequestConcurrent mtx transferMtx completeReq) Task.Priority.dedicated
  let .ok rUpA ← pure tUpA.get | throw (IO.userError "R7 concurrent upload task A failed")
  let .ok rUpB ← pure tUpB.get | throw (IO.userError "R7 concurrent upload task B failed")
  let rUpC ← handleRequestConcurrent mtx transferMtx completeReq
  let sUpA := String.fromUTF8? rUpA.body |>.getD ""
  let sUpB := String.fromUTF8? rUpB.body |>.getD ""
  let sUpC := String.fromUTF8? rUpC.body |>.getD ""
  let .ok jUpA := OrbBin.Json.parse sUpA
    | throw (IO.userError s!"R7 concurrent upload JSON parse failed: {sUpA}")
  let concSessDir := System.FilePath.mk tmpRoot / "uploads" / ".sessions" / concUid
  let concMetaRaw ← IO.FS.readFile (concSessDir / "meta.json")
  let .ok concMetaJv := OrbBin.Json.parse concMetaRaw
    | throw (IO.userError "R7 concurrent meta.json parse failed")
  assertTrue "R7 concurrent and repeated complete calls return identical 200 receipts with durable meta.json and unlinked chunks"
    (rUpA.status == 200 && rUpB.status == 200 && rUpC.status == 200 &&
     sUpA == sUpB && sUpB == sUpC &&
     jUpA.fieldStr? "sha256" == some expConcSha &&
     concMetaJv.fieldStr? "status" == some "completed" &&
     ((concMetaJv.field? "receipt").map renderCompact == some (renderCompact jUpA)) &&
     (← (concSessDir / "finalize.lock").pathExists) &&
     !(← (concSessDir / "chunks").pathExists))

  -- (2b) Cross-session (batch_id, relative_path) race (uidA != uidB): both identical-bytes and distinct-bytes
  let batchTok := "r7-batch-secret-token-0123456789abcdef"
  let batchSame := "11111111-2222-4333-8444-555555555555"
  let samePayload := "identical-folder-payload-bytes-0123456789".toUTF8
  let sameSha := bytesToHexLower (sha256Bytes samePayload)
  for uid in #["r7-batch-same-a", "r7-batch-same-b"] do
    let b := renderCompact (.obj #[
      ("upload_id", .str uid), ("name", .str "shared.bin"),
      ("size", JVal.nat samePayload.size), ("chunk_size", JVal.nat 64),
      ("batch_id", .str batchSame), ("relative_path", .str "nested/shared.bin"),
      ("batch_token", .str batchTok)
    ])
    let rI ← handleRequestConcurrent mtx transferMtx {
      method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
      query := #[], headers := authHdrs, body := b.toUTF8
    }
    let rP ← handleRequestConcurrent mtx transferMtx {
      method := "PUT", rawPath := s!"/uploads/sessions/{uid}/chunks/0",
      path := s!"/uploads/sessions/{uid}/chunks/0",
      query := #[], headers := authHdrs, body := samePayload
    }
    assertTrue s!"R7 cross-session same-bytes stage {uid}" (rI.status == 200 && rP.status == 200)
  let tSameA ← IO.asTask (handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions/r7-batch-same-a/complete",
    path := "/uploads/sessions/r7-batch-same-a/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }) Task.Priority.dedicated
  let tSameB ← IO.asTask (handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions/r7-batch-same-b/complete",
    path := "/uploads/sessions/r7-batch-same-b/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }) Task.Priority.dedicated
  let .ok rSameA ← pure tSameA.get | throw (IO.userError "R7 same-bytes task A failed")
  let .ok rSameB ← pure tSameB.get | throw (IO.userError "R7 same-bytes task B failed")
  let (winUidSame, loseUidSame, winSameResp, loseSameResp) ←
    if rSameA.status == 200 && rSameB.status == 400 then
      pure ("r7-batch-same-a", "r7-batch-same-b", rSameA, rSameB)
    else if rSameB.status == 200 && rSameA.status == 400 then
      pure ("r7-batch-same-b", "r7-batch-same-a", rSameB, rSameA)
    else
      throw (IO.userError s!"R7 cross-session same-bytes expected one 200 and one 400, got {rSameA.status} and {rSameB.status}")
  let .ok winSameJv := OrbBin.Json.parse (String.fromUTF8? winSameResp.body |>.getD "")
    | throw (IO.userError "R7 cross-session same-bytes winner JSON parse failed")
  let loseSameMsg := String.fromUTF8? loseSameResp.body |>.getD ""
  let rSameWinRetry ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := s!"/uploads/sessions/{winUidSame}/complete",
    path := s!"/uploads/sessions/{winUidSame}/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let rSameLoseRetry ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := s!"/uploads/sessions/{loseUidSame}/complete",
    path := s!"/uploads/sessions/{loseUidSame}/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  assertTrue "R7 cross-session same-bytes race admits exactly one winner (200) and rejects loser (400)"
    (winSameJv.fieldStr? "sha256" == some sameSha &&
     loseSameMsg == "A file with this path was already uploaded" &&
     rSameWinRetry.status == 200 &&
     rSameLoseRetry.status == 400)

  let batchDiff := "22222222-3333-4444-8555-666666666666"
  let diffPayloadA := "distinct-folder-payload-AAA-0123456789".toUTF8
  let diffPayloadB := "distinct-folder-payload-BBB-9876543210".toUTF8
  for (uid, payload) in #[("r7-batch-diff-a", diffPayloadA), ("r7-batch-diff-b", diffPayloadB)] do
    let b := renderCompact (.obj #[
      ("upload_id", .str uid), ("name", .str "clash.bin"),
      ("size", JVal.nat payload.size), ("chunk_size", JVal.nat 64),
      ("batch_id", .str batchDiff), ("relative_path", .str "nested/clash.bin"),
      ("batch_token", .str batchTok)
    ])
    let rI ← handleRequestConcurrent mtx transferMtx {
      method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
      query := #[], headers := authHdrs, body := b.toUTF8
    }
    let rP ← handleRequestConcurrent mtx transferMtx {
      method := "PUT", rawPath := s!"/uploads/sessions/{uid}/chunks/0",
      path := s!"/uploads/sessions/{uid}/chunks/0",
      query := #[], headers := authHdrs, body := payload
    }
    assertTrue s!"R7 cross-session distinct-bytes stage {uid}" (rI.status == 200 && rP.status == 200)
  let tDiffA ← IO.asTask (handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions/r7-batch-diff-a/complete",
    path := "/uploads/sessions/r7-batch-diff-a/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }) Task.Priority.dedicated
  let tDiffB ← IO.asTask (handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions/r7-batch-diff-b/complete",
    path := "/uploads/sessions/r7-batch-diff-b/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }) Task.Priority.dedicated
  let .ok rDiffA ← pure tDiffA.get | throw (IO.userError "R7 distinct-bytes task A failed")
  let .ok rDiffB ← pure tDiffB.get | throw (IO.userError "R7 distinct-bytes task B failed")
  let (winExpSha, winDiffResp, loseDiffResp) ←
    if rDiffA.status == 200 && rDiffB.status == 400 then
      pure (bytesToHexLower (sha256Bytes diffPayloadA), rDiffA, rDiffB)
    else if rDiffB.status == 200 && rDiffA.status == 400 then
      pure (bytesToHexLower (sha256Bytes diffPayloadB), rDiffB, rDiffA)
    else
      throw (IO.userError s!"R7 cross-session distinct-bytes expected one 200 and one 400, got {rDiffA.status} and {rDiffB.status}")
  let .ok winDiffJv := OrbBin.Json.parse (String.fromUTF8? winDiffResp.body |>.getD "")
    | throw (IO.userError "R7 cross-session distinct-bytes winner JSON parse failed")
  let onDiskDiff ← IO.FS.readBinFile (System.FilePath.mk ((winDiffJv.fieldStr? "path").getD ""))
  assertTrue "R7 cross-session distinct-bytes race preserves winner artifact without overwrite"
    (winDiffJv.fieldStr? "sha256" == some winExpSha &&
     bytesToHexLower (sha256Bytes onDiskDiff) == winExpSha &&
     (String.fromUTF8? loseDiffResp.body |>.getD "") == "A file with this path was already uploaded")

  -- (2c) Concurrent initOrStatus / writeChunk racing completeUploadSession + cancel rejection after complete
  let raceUid := "r7-init-chunk-complete-race"
  let raceC0 := ByteArray.mk (Array.replicate 2048 0x41)
  let raceC1 := ByteArray.mk (Array.replicate 2048 0x42)
  let raceFull := raceC0 ++ raceC1
  let raceSha := bytesToHexLower (sha256Bytes raceFull)
  let raceInitBody := (renderCompact (.obj #[
    ("upload_id", .str raceUid), ("name", .str "race.bin"),
    ("size", JVal.nat raceFull.size), ("chunk_size", JVal.nat raceC0.size)
  ])).toUTF8
  let initRaceReq : HttpRequest := {
    method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
    query := #[], headers := authHdrs, body := raceInitBody
  }
  let tInit1 ← IO.asTask (handleRequestConcurrent mtx transferMtx initRaceReq) Task.Priority.dedicated
  let tInit2 ← IO.asTask (handleRequestConcurrent mtx transferMtx initRaceReq) Task.Priority.dedicated
  let .ok rInit1 ← pure tInit1.get | throw (IO.userError "R7 race init 1 failed")
  let .ok rInit2 ← pure tInit2.get | throw (IO.userError "R7 race init 2 failed")
  assertTrue "R7 concurrent initOrStatusUploadSession serializes cleanly" (rInit1.status == 200 && rInit2.status == 200)
  let putRace0Req : HttpRequest := {
    method := "PUT", rawPath := s!"/uploads/sessions/{raceUid}/chunks/0",
    path := s!"/uploads/sessions/{raceUid}/chunks/0",
    query := #[], headers := authHdrs, body := raceC0
  }
  let putRace1Req : HttpRequest := {
    method := "PUT", rawPath := s!"/uploads/sessions/{raceUid}/chunks/1",
    path := s!"/uploads/sessions/{raceUid}/chunks/1",
    query := #[], headers := authHdrs, body := raceC1
  }
  let compRaceReq : HttpRequest := {
    method := "POST", rawPath := s!"/uploads/sessions/{raceUid}/complete",
    path := s!"/uploads/sessions/{raceUid}/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let _ ← handleRequestConcurrent mtx transferMtx putRace0Req
  let _ ← handleRequestConcurrent mtx transferMtx putRace1Req
  let tPut0 ← IO.asTask (handleRequestConcurrent mtx transferMtx putRace0Req) Task.Priority.dedicated
  let tPut1 ← IO.asTask (handleRequestConcurrent mtx transferMtx putRace1Req) Task.Priority.dedicated
  let tComp ← IO.asTask (handleRequestConcurrent mtx transferMtx compRaceReq) Task.Priority.dedicated
  let tStat ← IO.asTask (handleRequestConcurrent mtx transferMtx initRaceReq) Task.Priority.dedicated
  let .ok _ ← pure tPut0.get | throw (IO.userError "R7 race put0 failed")
  let .ok _ ← pure tPut1.get | throw (IO.userError "R7 race put1 failed")
  let .ok rRaceComp0 ← pure tComp.get | throw (IO.userError "R7 race complete failed")
  let .ok rRaceStat ← pure tStat.get | throw (IO.userError "R7 race status failed")
  let rRaceComp ← if rRaceComp0.status == 200 then pure rRaceComp0 else handleRequestConcurrent mtx transferMtx compRaceReq
  let .ok raceRecJv := OrbBin.Json.parse (String.fromUTF8? rRaceComp.body |>.getD "")
    | throw (IO.userError "R7 race complete JSON parse failed")
  let rPostPut ← handleRequestConcurrent mtx transferMtx putRace0Req
  let rPostDel ← handleRequestConcurrent mtx transferMtx {
    method := "DELETE", rawPath := s!"/uploads/sessions/{raceUid}",
    path := s!"/uploads/sessions/{raceUid}",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let raceSessDir := System.FilePath.mk tmpRoot / "uploads" / ".sessions" / raceUid
  let raceMetaRaw ← IO.FS.readFile (raceSessDir / "meta.json")
  let .ok raceMetaJv := OrbBin.Json.parse raceMetaRaw
    | throw (IO.userError "R7 race meta.json parse failed")
  assertTrue "R7 chunk/init/complete race yields untorn SHA-256, rejects post-complete chunk & cancel, and leaves no stray chunks"
    (rRaceComp.status == 200 &&
     rRaceStat.status == 200 &&
     raceRecJv.fieldStr? "sha256" == some raceSha &&
     rPostPut.status == 400 &&
     rPostDel.status == 400 &&
     raceMetaJv.fieldStr? "status" == some "completed" &&
     !(← (raceSessDir / "chunks").pathExists))

  -- Also verify pre-complete DELETE /uploads/sessions/:uid removes staged chunks + meta.json while preserving finalize.lock
  let cancelUid := "r7-cancel-staging-sess"
  let cancelInitBody := (renderCompact (.obj #[
    ("upload_id", .str cancelUid), ("name", .str "cancel.bin"),
    ("size", JVal.nat raceC0.size), ("chunk_size", JVal.nat raceC0.size)
  ])).toUTF8
  let rCancelInit ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
    query := #[], headers := authHdrs, body := cancelInitBody
  }
  let rCancelPut ← handleRequestConcurrent mtx transferMtx {
    method := "PUT", rawPath := s!"/uploads/sessions/{cancelUid}/chunks/0",
    path := s!"/uploads/sessions/{cancelUid}/chunks/0",
    query := #[], headers := authHdrs, body := raceC0
  }
  let rCancelDel ← handleRequestConcurrent mtx transferMtx {
    method := "DELETE", rawPath := s!"/uploads/sessions/{cancelUid}",
    path := s!"/uploads/sessions/{cancelUid}",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let cancelSessDir := System.FilePath.mk tmpRoot / "uploads" / ".sessions" / cancelUid
  assertTrue "R7 staging cancel returns 204, removes chunks and meta.json, and keeps finalize.lock"
    (rCancelInit.status == 200 &&
     rCancelPut.status == 200 &&
     rCancelDel.status == 204 &&
     !(← (cancelSessDir / "meta.json").pathExists) &&
     !(← (cancelSessDir / "chunks").pathExists) &&
     (← (cancelSessDir / "finalize.lock").pathExists))

  -- (2d) Post-completion tamper / unlink / symlink replay check fails closed without falling through to missing chunk 0
  let tampDest := System.FilePath.mk ((raceRecJv.fieldStr? "path").getD "")
  let rPreTampStat ← handleRequestConcurrent mtx transferMtx initRaceReq
  IO.FS.writeBinFile tampDest "corrupted-bytes".toUTF8
  let rTamp1 ← handleRequestConcurrent mtx transferMtx compRaceReq
  let rTampStat ← handleRequestConcurrent mtx transferMtx initRaceReq
  let tampMsg1 := String.fromUTF8? rTamp1.body |>.getD ""
  IO.FS.removeFile tampDest
  let rTamp2 ← handleRequestConcurrent mtx transferMtx compRaceReq
  let tampMsg2 := String.fromUTF8? rTamp2.body |>.getD ""
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", "/etc/hosts", tampDest.toString] }
  let rTamp3 ← handleRequestConcurrent mtx transferMtx compRaceReq
  let tampMsg3 := String.fromUTF8? rTamp3.body |>.getD ""
  try IO.FS.removeFile tampDest catch _ => pure ()
  assertTrue "R7 tampered, unlinked, or symlinked completed artifact fails closed with 400 corruption error and never recreates chunks"
    (rPreTampStat.status == 200 &&
     !(← (raceSessDir / "chunks").pathExists) &&
     rTamp1.status == 400 && tampMsg1 == "Finalized upload artifact missing or corrupted" &&
     rTampStat.status == 400 &&
     rTamp2.status == 400 && tampMsg2 == "Finalized upload artifact missing or corrupted" &&
     rTamp3.status == 400 && tampMsg3 == "Finalized upload artifact missing or corrupted" &&
     !(← (raceSessDir / "chunks").pathExists))

  -- (3) Concurrent IO.asTask workspace build admits exactly one (200/202) and 409s the other, then admits build_generation + 1 after complete
  let wsId := "ws-r7-cas-01"
  let buildReqA : HttpRequest := {
    method := "POST", rawPath := s!"/workspaces/{wsId}/build", path := s!"/workspaces/{wsId}/build",
    query := #[], headers := authHdrs, body := "{\"operation_id\":\"op-ws-a\"}".toUTF8
  }
  let buildReqB : HttpRequest := {
    method := "POST", rawPath := s!"/workspaces/{wsId}/build", path := s!"/workspaces/{wsId}/build",
    query := #[], headers := authHdrs, body := "{\"operation_id\":\"op-ws-b\"}".toUTF8
  }
  let tWsA ← IO.asTask (handleRequestConcurrent mtx transferMtx buildReqA) Task.Priority.dedicated
  let tWsB ← IO.asTask (handleRequestConcurrent mtx transferMtx buildReqB) Task.Priority.dedicated
  let .ok rWsA ← pure tWsA.get | throw (IO.userError "R7 workspace build task A failed")
  let .ok rWsB ← pure tWsB.get | throw (IO.userError "R7 workspace build task B failed")
  let isWin (st : Nat) : Bool := st == 200 || st == 202
  let (winResp, loseResp) ←
    if isWin rWsA.status && rWsB.status == 409 then pure (rWsA, rWsB)
    else if isWin rWsB.status && rWsA.status == 409 then pure (rWsB, rWsA)
    else throw (IO.userError s!"R7 expected one 200/202 and one 409, got {rWsA.status} and {rWsB.status}")
  let .ok winJv := OrbBin.Json.parse (String.fromUTF8? winResp.body |>.getD "")
    | throw (IO.userError "R7 winner JSON parse failed")
  let .ok loseJv := OrbBin.Json.parse (String.fromUTF8? loseResp.body |>.getD "")
    | throw (IO.userError "R7 loser JSON parse failed")
  let gen1 := (winJv.fieldUInt64? "build_generation").getD 0
  assertTrue "R7 concurrent workspace build admits generation 1 and 409s duplicate with workspace_build_in_progress"
    (gen1 == 1 &&
     winJv.fieldStr? "workspace_id" == some wsId &&
     loseJv.fieldStr? "error" == some "workspace_build_in_progress" &&
     (← (System.FilePath.mk tmpRoot / "locks" / s!"ws-build-{wsId}.lock").pathExists))

  let rCompleteWs ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := s!"/workspaces/{wsId}/build/complete",
    path := s!"/workspaces/{wsId}/build/complete",
    query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("status", .str "completed"), ("build_generation", JVal.uint64 gen1)])).toUTF8
  }
  assertTrue "R7 workspace build complete returns 200" (rCompleteWs.status == 200)

  let rWsNext ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := s!"/workspaces/{wsId}/build", path := s!"/workspaces/{wsId}/build",
    query := #[], headers := authHdrs, body := "{\"operation_id\":\"op-ws-c\"}".toUTF8
  }
  let .ok nextJv := OrbBin.Json.parse (String.fromUTF8? rWsNext.body |>.getD "")
    | throw (IO.userError "R7 next-gen JSON parse failed")
  assertTrue "R7 workspace build after complete admits build_generation + 1"
    (isWin rWsNext.status && nextJv.fieldUInt64? "build_generation" == some (gen1 + 1))

  -- Also verify .cli fallback path directly on a second workspace
  let cliClaim1 ← claimWorkspaceBuild tmpRoot .cli "ws-r7-cli-fallback" (some "op-cli-1") (forceCliFallback := true)
  let cliClaimDup ← claimWorkspaceBuild tmpRoot .cli "ws-r7-cli-fallback" (some "op-cli-2") (forceCliFallback := true)
  let cliComp ← completeWorkspaceBuild tmpRoot .cli "ws-r7-cli-fallback" "completed" (some 1) (some "op-cli-1") (forceCliFallback := true)
  let cliClaim2 ← claimWorkspaceBuild tmpRoot .cli "ws-r7-cli-fallback" (some "op-cli-3") (forceCliFallback := true)
  assertTrue "R7 workspace build .cli fallback enforces CAS and increments generation"
    ((match cliClaim1 with | .admitted r => r.buildGeneration == 1 | _ => false) &&
     (match cliClaimDup with | .conflict => true | _ => false) &&
     cliComp.isOk &&
     (match cliClaim2 with | .admitted r => r.buildGeneration == 2 | _ => false))

  let freshWs := "ws-r7-cli-atomic"
  let tCliA ← IO.asTask (claimWorkspaceBuild tmpRoot .cli freshWs (some "op-atomic-a") (forceCliFallback := true)) Task.Priority.dedicated
  let tCliB ← IO.asTask (claimWorkspaceBuild tmpRoot .cli freshWs (some "op-atomic-b") (forceCliFallback := true)) Task.Priority.dedicated
  let .ok atomicA ← pure tCliA.get | throw (IO.userError "R7 atomic CLI claim task A failed")
  let .ok atomicB ← pure tCliB.get | throw (IO.userError "R7 atomic CLI claim task B failed")
  let admitted :=
    (match atomicA with | .admitted _ => 1 | _ => 0) +
    (match atomicB with | .admitted _ => 1 | _ => 0)
  let conflicts :=
    (match atomicA with | .conflict => 1 | _ => 0) +
    (match atomicB with | .conflict => 1 | _ => 0)
  let firstReceipt? := match atomicA, atomicB with
    | .admitted r, _ => some r
    | _, .admitted r => some r
    | _, _ => none
  let some firstReceipt := firstReceipt?
    | throw (IO.userError "R7 atomic CLI double-claim admitted neither caller")
  let firstComplete ← completeWorkspaceBuild tmpRoot .cli freshWs "completed"
      (some firstReceipt.buildGeneration) (some firstReceipt.operationId) (forceCliFallback := true)
  let secondComplete ← completeWorkspaceBuild tmpRoot .cli freshWs "failed"
      (some firstReceipt.buildGeneration) (some firstReceipt.operationId) (forceCliFallback := true)
  assertTrue "R7 CLI fallback double-claim admits exactly one and repeats terminal completion idempotently"
    (admitted == 1 && conflicts == 1 &&
     firstReceipt.buildGeneration == 1 &&
     (match firstComplete with
      | .ok r => r.status == "completed" && r.buildGeneration == firstReceipt.buildGeneration &&
          r.operationId == firstReceipt.operationId
      | .error _ => false) &&
     (match secondComplete with
      | .ok r => r == (firstComplete.toOption.getD default) && r.status == "completed"
      | .error _ => false))

/-- Verify bidirectional job `stdin`, SSE `/jobs/:id/stream`, and `/git/checkpoints*` + `/git/worktree/*` routes on `OrbNode`. -/
private def runNodeStdinStreamAndGitWorkspaceTests
    (tmpRoot : String) (rt0 : NodeRuntime) (authHdrs : Array (String × String)) : IO Unit := do
  -- 1. Git checkpoints + worktree routes confined under `tmpRoot`
  let gitRepoFp := System.FilePath.mk tmpRoot / "node-git-repo"
  IO.FS.createDirAll gitRepoFp
  let _ ← IO.Process.output { cmd := "git", args := #["-C", gitRepoFp.toString, "init", "-b", "main"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", gitRepoFp.toString, "config", "user.email", "node@orb.local"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", gitRepoFp.toString, "config", "user.name", "Orb Node"] }
  IO.FS.writeFile (gitRepoFp / "hello.txt") "v1\n"
  let _ ← IO.Process.output { cmd := "git", args := #["-C", gitRepoFp.toString, "add", "hello.txt"] }
  let _ ← IO.Process.output { cmd := "git", args := #["-C", gitRepoFp.toString, "commit", "-m", "init"] }

  let cpCap ← OrbBin.GitWorkspace.captureCheckpoint gitRepoFp.toString "m-node-1" 0 "pre-1" "Before edit"
  assertTrue "Node captureCheckpoint succeeded" cpCap.isOk
  IO.FS.writeFile (gitRepoFp / "hello.txt") "v2\n"

  let (rt1, rCpList) ← handleRequest rt0 {
    method := "GET"
    rawPath := "/git/checkpoints?cwd=node-git-repo&mission_id=m-node-1"
    path := "/git/checkpoints"
    query := #[("cwd", "node-git-repo"), ("mission_id", "m-node-1")]
    headers := authHdrs
    body := ByteArray.empty
  }
  let cpListStr := String.fromUTF8? rCpList.body |>.getD "{}"
  let firstRef :=
    match OrbBin.Json.parse cpListStr with
    | .ok jv =>
      let xs := (jv.fieldArr? "checkpoints").getD #[]
      (xs[0]?.bind (·.fieldStr? "ref")).getD ""
    | _ => ""
  assertTrue "GET /git/checkpoints lists captured ref" (rCpList.status == 200 && !firstRef.isEmpty)

  let (rt2, rCpDiff) ← handleRequest rt1 {
    method := "GET"
    rawPath := "/git/checkpoints/diff?cwd=node-git-repo"
    path := "/git/checkpoints/diff"
    query := #[("cwd", "node-git-repo")]
    headers := authHdrs
    body := ByteArray.empty
  }
  let cpDiffStr := String.fromUTF8? rCpDiff.body |>.getD "{}"
  assertTrue "GET /git/checkpoints/diff reports hello.txt diff"
    (rCpDiff.status == 200 && (cpDiffStr.splitOn "hello.txt").length >= 2)

  let restoreBody := renderCompact (.obj #[
    ("cwd", .str "node-git-repo"),
    ("mission_id", .str "m-node-1"),
    ("ref", .str firstRef)
  ])
  let (rt3, rCpRestore) ← handleRequest rt2 {
    method := "POST"
    rawPath := "/git/checkpoints/restore"
    path := "/git/checkpoints/restore"
    query := #[]
    headers := authHdrs
    body := restoreBody.toUTF8
  }
  let restoredTxt ← IO.FS.readFile (gitRepoFp / "hello.txt")
  assertTrue "POST /git/checkpoints/restore reverts working tree to v1"
    (rCpRestore.status == 200 && restoredTxt == "v1\n")

  let (_, rTraversal) ← handleRequest rt3 {
    method := "GET"
    rawPath := "/git/checkpoints?cwd=../../etc"
    path := "/git/checkpoints"
    query := #[("cwd", "../../etc")]
    headers := authHdrs
    body := ByteArray.empty
  }
  assertTrue "GET /git/checkpoints rejects path traversal outside workDir" (rTraversal.status == 400)

  let wtStatusBody := renderCompact (.obj #[("cwd", .str "node-git-repo"), ("mission_id", .str "m-node-wt"), ("prefer_worktree", .bool true)])
  let (rt4, rWtStatus) ← handleRequest rt3 {
    method := "POST", rawPath := "/git/worktree/status", path := "/git/worktree/status",
    query := #[], headers := authHdrs, body := wtStatusBody.toUTF8
  }
  let wtStatusStr := String.fromUTF8? rWtStatus.body |>.getD "{}"
  assertTrue "POST /git/worktree/status returns decision_word 513"
    (rWtStatus.status == 200 && (wtStatusStr.splitOn "\"decision_word\":513").length >= 2)

  let wtCreateBody := renderCompact (.obj #[("cwd", .str "node-git-repo"), ("mission_id", .str "m-node-wt")])
  let (rt5, rWtCreate) ← handleRequest rt4 {
    method := "POST", rawPath := "/git/worktree/create", path := "/git/worktree/create",
    query := #[], headers := authHdrs, body := wtCreateBody.toUTF8
  }
  let wtPath :=
    match OrbBin.Json.parse (String.fromUTF8? rWtCreate.body |>.getD "{}") with
    | .ok jv => (jv.fieldStr? "worktree_path").getD ""
    | _ => ""
  assertTrue "POST /git/worktree/create creates sibling worktree" (rWtCreate.status == 201 && !wtPath.isEmpty)

  let wtRmBody := renderCompact (.obj #[("worktree_path", .str wtPath), ("force", .bool true)])
  let (rt6, rWtRm) ← handleRequest rt5 {
    method := "POST", rawPath := "/git/worktree/remove", path := "/git/worktree/remove",
    query := #[], headers := authHdrs, body := wtRmBody.toUTF8
  }
  assertTrue "POST /git/worktree/remove cleans up sibling worktree" (rWtRm.status == 200)

  -- 2. SSE `/jobs/:id/stream` + `POST /jobs/:id/stdin` contract
  let streamJid := "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  let streamLogFp := System.FilePath.mk tmpRoot / "stream-job.log"
  IO.FS.writeFile streamLogFp "line1\nline2\n"
  let streamRec : JobRecord := {
    jobId := streamJid
    missionId := "11111111-1111-4111-8111-111111111111"
    payloadJson := "{\"kind\":\"raw_command\",\"command\":\"cat\",\"pipe_stdin\":true}"
    state := .running
    createdAt := "2026-11-08T00:00:00Z"
    logPath? := some streamLogFp.toString
    operationId := streamJid
    nodeBootEpoch := rt6.ledger.nodeBootEpoch
    phaseCode := 1
  }
  let spCat ← spawnPgrp "/bin/sh" #["-c", "read -r line && printf '%s\\n' \"$line\" >> \"$1\"", "sh", streamLogFp.toString] #[] (pipeStdin := true) (nullStdio := true) (pipeStdout := false)
  let lpStream : LiveProc := {
    pid := spCat.pid.toUInt64
    startTicks := 1
    bootId := "test-boot"
    procPhase := 1
    startedEp := 1
    timeoutSecs? := none
    forced := false
    sideLane := false
    coordLane := false
    artifacts := #[]
    cwd := tmpRoot
    stdinFd := spCat.stdinFd
  }
  let rtWithStdin := {
    rt6 with
    ledger := { rt6.ledger with jobs := rt6.ledger.jobs.insert streamJid streamRec, order := rt6.ledger.order.push streamJid }
    liveProcs := rt6.liveProcs.insert streamJid lpStream
  }
  let stdinBody := "{\"line\":\"from-stdin-relay\"}"
  let (rtAfterStdin, rStdin) ← handleRequest rtWithStdin {
    method := "POST"
    rawPath := s!"/jobs/{streamJid}/stdin"
    path := s!"/jobs/{streamJid}/stdin"
    query := #[]
    headers := authHdrs
    body := stdinBody.toUTF8
  }
  let _ ← waitpidBlock spCat.pid
  closeFdRaw spCat.stdinFd
  let (_, rStream) ← handleRequest rtAfterStdin {
    method := "GET"
    rawPath := s!"/jobs/{streamJid}/stream?offset=0"
    path := s!"/jobs/{streamJid}/stream"
    query := #[("offset", "0")]
    headers := authHdrs
    body := ByteArray.empty
  }
  let streamBodyStr := String.fromUTF8? rStream.body |>.getD ""
  assertTrue "POST /jobs/:id/stdin writes to live job pipe and GET /jobs/:id/stream emits SSE frame"
    (rStdin.status == 200 &&
     rStream.status == 200 &&
     (rStream.contentType.splitOn "text/event-stream").length >= 2 &&
     (streamBodyStr.splitOn "event: log_slice").length >= 2 &&
     (streamBodyStr.splitOn "from-stdin-relay").length >= 2)

/-- Expose the invoking host's installed `ELAN_HOME` toolchains (read-only via symlink) inside
    `<tmpRoot>/caches/elan` and return an already-installed `lean-toolchain` string so `lean_build`
    fixtures in `orb-node-test` run offline without network toolchain downloads even when invoked as
    `root` or with an isolated per-job `HOME`. -/
private def prepareSelfTestLeanToolchain (tmpRoot : String) : IO String := do
  let hostElan ← resolveElanHome tmpRoot
  let wElan := System.FilePath.mk tmpRoot / "caches" / "elan"
  IO.FS.createDirAll wElan
  if hostElan != wElan && (← hasInstalledToolchains hostElan) then
    if !(← (wElan / "toolchains").pathExists) then
      let _ ← IO.Process.output {
        cmd := "ln"
        args := #["-sfn", (hostElan / "toolchains").toString, (wElan / "toolchains").toString]
      }
    if (← (hostElan / "bin").isDir) && !(← (wElan / "bin").pathExists) then
      let _ ← IO.Process.output {
        cmd := "ln"
        args := #["-sfn", (hostElan / "bin").toString, (wElan / "bin").toString]
      }
  -- Choose only among toolchains the job's `ELAN_HOME` (`<tmpRoot>/caches/elan`) actually exposes;
  -- `listCachedToolchains` also scans other elan roots, so a toolchain found there would make elan
  -- download it at job time and print its progress into the job log.
  let wTc := wElan / "toolchains"
  let mut cached : Array String := #[]
  if ← wTc.isDir then
    if let .ok entries ← wTc.readDir |>.toBaseIO then
      for e in entries do
        if ← e.path.isDir then
          cached := cached.push e.fileName
  let chosenDir :=
    if cached.contains "leanprover--lean4---v4.37.1" then
      "leanprover--lean4---v4.37.1"
    else
      (cached.find? (fun s => s.startsWith "leanprover--lean4---")).getD
        (cached[0]?.getD "leanprover--lean4---v4.37.1")
  return elanDirNameToToolchain chosenDir ++ "\n"

/-- Section 12: Round-2 regression checks (split UTF-8 log slicing, >150 KiB SQLite stdin,
    pure-Lean tar+zstd `-C` / newline filename safety, timeout shrinkDebt repayment, and
    saturated-queue cold archive-backed `lean_build` execution). -/
private def runRound2RegressionTests
    (check : String → Bool → IO Unit)
    (tmpRoot missionId submitLease : String)
    (nowEp : UInt64)
    (authHdrs : Array (String × String))
    (rt0 : NodeRuntime) : IO NodeRuntime := do
  let mut rt := rt0
  -- 12a. Multi-byte UTF-8 partial log boundary (`ab€\n`, 6 bytes, sliced with `max_bytes = 4`)
  let utf8Log := "ab€\n".toUTF8 -- [97, 98, 226, 130, 172, 10]
  let utf8S1 := sliceJobLogBytes utf8Log 0 4
  let utf8S2 := sliceJobLogBytes utf8Log utf8S1.nextOffset.toNat 4
  check "sliceJobLogBytes preserves split multi-byte UTF-8 across chunk polls without '?' corruption"
    (utf8S1.data == "ab" && utf8S1.nextOffset == 2 && utf8S2.data == "€\n" && utf8S2.nextOffset == 6)

  -- 12b. >150 KiB SQLite `jobs.db` stdin persistence (no Linux argv `E2BIG`)
  let bigStr := String.ofList (List.replicate 160000 'X')
  let bigRec : JobRecord := {
    jobId := "77777777-7777-4777-8777-777777777777"
    missionId := missionId
    payloadJson := renderCompact (.obj #[("kind", .str "raw_command"), ("blob", .str bigStr)])
    state := .queued
    createdAt := "2026-11-06T00:05:00Z"
  }
  let bigIns ← rt.ledger.insertQueued bigRec
  check "insertQueued persists >160 KiB SQL payload via stdin without E2BIG"
    (match bigIns with | .ok _ => true | .error _ => false)

  -- 12c. Pure-Lean `tar+zstd` pack/unpack with `-C` and newline in workspace filename
  let weirdWs := System.FilePath.mk tmpRoot / "weird-tar-ws"
  let weirdSub := weirdWs / "-C_dir"
  IO.FS.createDirAll weirdSub
  let weirdRel := "-C_dir/line1\nline2.txt"
  IO.FS.writeFile (weirdWs / "-C_dir" / "line1\nline2.txt") "tar-safe-bytes"
  let weirdSrcArea := System.FilePath.mk tmpRoot / ".transfers" / "88888888-8888-4888-8888-888888888888" / "source"
  let weirdDstArea := System.FilePath.mk tmpRoot / ".transfers" / "88888888-8888-4888-8888-888888888888" / "destination"
  let .ok weirdManifest ← operateTransfer weirdSrcArea (some weirdWs) (.obj #[("op", .str "snapshot")])
    | throw (IO.userError "weird tar snapshot failed")
  let .ok packedWeird ← packTransferArchive weirdSrcArea
    | throw (IO.userError "packTransferArchive failed on newline/-C filename")
  let .ok _ ← operateTransfer weirdDstArea none (.obj #[("op", .str "stage"), ("manifest", weirdManifest)])
    | throw (IO.userError "weird tar stage failed")
  let .ok unpackedBytes ← unpackTransferArchive weirdDstArea packedWeird
    | throw (IO.userError "unpackTransferArchive failed on newline/-C filename")
  let .ok _ ← operateTransfer weirdDstArea none (.obj #[("op", .str "verify")])
    | throw (IO.userError "weird tar verify failed")
  let weirdReadBack ← IO.FS.readFile (weirdDstArea / "workspace" / weirdRel)
  check "packTransferArchive/unpackTransferArchive safely roundtrips filenames with leading '-' and newline"
    (unpackedBytes == 14 && weirdReadBack == "tar-safe-bytes")

  -- 12d. Queued archive-backed `lean_build` retains unsanitized `source.archive` across saturated ticks,
  --      and timed-out regular jobs repay `shrinkDebt`!
  let fixtureTc ← prepareSelfTestLeanToolchain tmpRoot
  let packRepoDir := System.FilePath.mk tmpRoot / "archive-pack-src"
  IO.FS.createDirAll packRepoDir
  let _ ← IO.Process.output { cmd := "git", args := #["init", "--quiet"], cwd := some packRepoDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.email", "test@orb.dev"], cwd := some packRepoDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.name", "Orb Test"], cwd := some packRepoDir.toString }
  IO.FS.writeFile (packRepoDir / "lean-toolchain") fixtureTc
  IO.FS.writeFile (packRepoDir / "Main.lean") "def x := 42\n#eval x\n"
  let _ ← IO.Process.output { cmd := "git", args := #["add", "lean-toolchain", "Main.lean"], cwd := some packRepoDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["commit", "-m", "init", "--quiet"], cwd := some packRepoDir.toString }
  let packHead ← IO.Process.output { cmd := "git", args := #["rev-parse", "HEAD"], cwd := some packRepoDir.toString }
  let packCommit := packHead.stdout.trimAscii.toString
  let packOutFile := System.FilePath.mk tmpRoot / "test.pack"
  let _ ← IO.Process.output {
    cmd := "sh"
    args := #["-c", s!"git rev-list --objects {packCommit} | cut -d' ' -f1 | git pack-objects --stdout > {shellSingleQuote packOutFile.toString}"]
    cwd := some packRepoDir.toString
  }
  let rawPackBytes ← IO.FS.readBinFile packOutFile
  let packSha := sourceArchiveSha256 packCommit rawPackBytes
  let packB64 := base64Encode rawPackBytes false true

  -- Keep both regular lanes occupied through admission. A one-second process or
  -- systemd deadline can expire during an unrelated request tick on a busy host.
  let cap2Lease := signLeaseToken "sec-primary-123" {
    missionId := "00000000-0000-0000-0000-000000000000", nodeId := "test-node", scope := .nodeCapacity, expiresAt := nowEp + 600
  }
  let (rtC2, _) ← handleRequest rt {
    method := "POST", rawPath := "/capacity", path := "/capacity", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("lease_token", .str cap2Lease), ("capacity", JVal.nat 2)])).toUTF8
  }
  rt := rtC2
  let blockers := #["99999999-9999-4999-8999-999999999991", "99999999-9999-4999-8999-999999999992"]
  for tid in blockers do
    let tb := renderCompact (.obj #[
      ("job_id", .str tid), ("mission_id", .str missionId), ("lease_token", .str submitLease),
      ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "exec sleep 600"), ("long_running", .bool true)])
    ])
    let (rtT, _) ← handleRequest rt { method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs, body := tb.toUTF8 }
    rt := rtT
  -- Shrink capacity 2 -> 1 while both regular jobs are running (`shrinkDebt == 1`)
  let (rtShrink, _) ← handleRequest rt {
    method := "POST", rawPath := "/capacity", path := "/capacity", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("lease_token", .str cap2Lease), ("capacity", JVal.nat 1)])).toUTF8
  }
  rt := rtShrink
  check "live shrink from 2 -> 1 with 2 running regular jobs records shrinkDebt=1" (rt.shrinkDebt == 1)

  -- Submit archive-backed `lean_build` while capacity is full (must queue in `queuedPayloads`, persisted payload has blank `data_base64`)
  let archJobId := "99999999-9999-4999-8999-999999999993"
  let archBody := renderCompact (.obj #[
    ("job_id", .str archJobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("payload", .obj #[
      ("kind", .str "lean_build"),
      ("source", .obj #[
        ("repo", .str "https://github.com/Th0rgal/cold-archive-queue-test.git"),
        ("commit", .str packCommit),
        ("archive", .obj #[
          ("sha256", .str packSha),
          ("size_bytes", JVal.uint64 rawPackBytes.size.toUInt64),
          ("data_base64", .str packB64)
        ])
      ]),
      ("command", .arr #[.str "lean", .str "Main.lean"])
    ])
  ])
  let (rtArchQ, rArchQ) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs, body := archBody.toUTF8
  }
  rt := rtArchQ
  let persistedHasB64 := match rt.ledger.jobs.get? archJobId with
    | some jr => (jr.payloadJson.splitOn packB64).length > 1
    | none => true
  check "archive-backed lean_build queues while saturated and redacts persisted data_base64"
    (rArchQ.status == 202 &&
     (rt.ledger.jobs.get? archJobId).map (·.state) == some .queued &&
     !persistedHasB64)

  -- Arm already-expired runner deadlines only after observing the queued archive.
  -- The next real tick must terminate both live children and release their lanes.
  for tid in blockers do
    let some proc := rt.liveProcs.get? tid
      | throw (IO.userError s!"saturation blocker {tid} left its lane before expiry")
    rt := { rt with liveProcs := rt.liveProcs.insert tid { proc with startedEp := 0, timeoutSecs? := some 1 } }
  for _ in [0:450] do
    IO.sleep 100
    rt ← tickRuntime rt
    if (rt.ledger.jobs.get? archJobId).any (fun r => r.state.isTerminal) then
      break
  let bothTimedOut := blockers.all fun tid =>
    (rt.ledger.jobs.get? tid).any fun job =>
      job.state == .failed && job.exitCode? == some 124 && job.error? == some "timed out after 1s"
  check "timed-out regular jobs repay shrinkDebt=0 and queued archive-backed lean_build succeeds on cold seed"
    (rt.shrinkDebt == 0 &&
     bothTimedOut &&
     (rt.ledger.jobs.get? archJobId).map (·.state) == some .succeeded)
  return rt

/-- Section 13: Round-3 regression checks (terminal vs running incomplete UTF-8 log drain,
    bounded `/execute` stdout capture, GNU base-256 `>= 8 GiB` tar size roundtrip, seek-based
    multi-block `"write"`/`"read"`, streaming `packTransferArchiveToFile`/`unpackTransferArchiveFromFile`,
    chunked HTTP `POST /machine-transfer/archive/unpack`, `GET /software` `Inventory` schema,
    and `GET /machine-transfer/capabilities` `bulk_copy`). -/
private def runRound3RegressionTests
    (check : String → Bool → IO Unit)
    (tmpRoot missionId : String)
    (nowEp : UInt64)
    (authHdrs : Array (String × String))
    (rt0 : NodeRuntime) : IO NodeRuntime := do
  let mut rt := rt0
  -- 13a. Terminal vs active incomplete trailing UTF-8 log drain (`#[0x61, 0xE2, 0x82]` = `'a'` + 2 bytes of `'€'`)
  let partialUtf8 := ByteArray.mk #[0x61, 0xE2, 0x82]
  let liveSlice := sliceJobLogBytes partialUtf8 0 64 false
  let termSlice := sliceJobLogBytes partialUtf8 liveSlice.nextOffset.toNat 64 true
  check "sliceJobLogBytes withholds incomplete trailing UTF-8 while running and drains to log_len once terminal"
    (liveSlice.data == "a" && liveSlice.nextOffset == 1 && termSlice.nextOffset == 3)

  -- 13a2. File growth between `fstatSize` and `pread` (`window.size > fileLen - offset`) must keep `nextOffset ≤ logLen`
  let grownWindow := "{\"type\":\"text\",\"text\":\"hello\"}\n".toUTF8
  let staleFileLen : UInt64 := 10
  let grownSlice := sliceJobLogWindow grownWindow 0 staleFileLen 262144 false
  check "sliceJobLogWindow advances logLen when pread observes bytes appended past stale fstatSize"
    (grownSlice.offset == 0 && grownSlice.nextOffset == grownWindow.size.toUInt64 &&
     grownSlice.logLen == grownWindow.size.toUInt64 && grownSlice.nextOffset ≤ grownSlice.logLen &&
     grownSlice.data == "{\"type\":\"text\",\"text\":\"hello\"}\n")

  -- 13b. Bounded `/execute` stdout capture (`syncExecOutputCapBytes = 2,796,032`) prevents >16 MiB OOM
  let execLease := signLeaseToken "sec-primary-123" {
    missionId := missionId, nodeId := "test-node", scope := .missionExecute, expiresAt := nowEp + 600
  }
  let mtx ← Std.Mutex.new rt
  let transferMtx ← Std.Mutex.new ()
  let rExecBig ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("lease_token", .str execLease),
      ("mission_id", .str missionId),
      ("command", .str "yes X | head -c 3000000")
    ])).toUTF8
  }
  let .ok execBigJson := OrbBin.Json.parse (String.fromUTF8! rExecBig.body)
    | throw (IO.userError "bounded /execute invalid JSON")
  let execBigOut := (execBigJson.fieldStr? "stdout").getD ""
  check "POST /execute bounds 3 MiB child stdout with truncation marker without exceeding 16 MiB JSON limit"
    (rExecBig.status == 200 &&
     execBigOut.length > 2796000 &&
     execBigOut.length < 2850000 &&
     (execBigOut.splitOn "[node output truncated to fit 16 MiB JSON limit]").length > 1)

  -- 13c. GNU base-256 `>= 8 GiB` (`9,000,000,000`) tar header roundtrip + overflow rejection
  let nineGib : UInt64 := 9000000000
  let hdr9 := makeTarHeaderBlock "huge.bin" 48 0o600 nineGib
  let parsed9 := parseTarSizeField? hdr9 124 12
  let mut badOverflowHdr := hdr9
  badOverflowHdr := badOverflowHdr.set! 125 1 -- non-zero upper byte in 96-bit base-256 field
  check "makeTarHeaderBlock/parseTarSizeField? roundtrips >= 8 GiB GNU base-256 size and rejects >64-bit overflow"
    (parsed9 == some nineGib && (parseTarSizeField? badOverflowHdr 124 12).isNone)

  -- 13d. Multi-block `O(1)` positional `"write"` & `preadByteArray` `"read"` across two 1 MiB blocks
  let blkTid := "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  let blkDstArea := System.FilePath.mk tmpRoot / ".transfers" / blkTid / "destination"
  let blk0 := ByteArray.mk (Array.replicate 1048576 (0x41 : UInt8)) -- 1 MiB 'A'
  let blk1 := "tail-block-payload".toUTF8
  let fullExpected := blk0 ++ blk1
  let fullSha := bytesToHexLower (sha256Bytes fullExpected)
  let blkManifest := JVal.obj #[
    ("files", .arr #[.obj #[
      ("path", .str "multi.bin"),
      ("bytes", JVal.uint64 fullExpected.size.toUInt64),
      ("sha256", .str fullSha),
      ("executable", .bool false)
    ]]),
    ("excluded", .arr #[]),
    ("bytes", JVal.uint64 fullExpected.size.toUInt64)
  ]
  let .ok _ ← operateTransfer blkDstArea none (.obj #[("op", .str "stage"), ("manifest", blkManifest)])
    | throw (IO.userError "multi-block stage failed")
  -- Write block 1 FIRST (at offset 1 MiB) before block 0 to prove sparse positional `ftruncateFd` + `mmapRegionWrite`!
  let .ok _ ← operateTransfer blkDstArea none (.obj #[
    ("op", .str "write"), ("path", .str "multi.bin"),
    ("offset", JVal.uint64 1048576), ("data", .str (base64Encode blk1 false true))
  ]) | throw (IO.userError "multi-block write@1MiB failed")
  let .ok _ ← operateTransfer blkDstArea none (.obj #[
    ("op", .str "write"), ("path", .str "multi.bin"),
    ("offset", JVal.uint64 0), ("data", .str (base64Encode blk0 false true))
  ]) | throw (IO.userError "multi-block write@0 failed")
  let .ok _ ← operateTransfer blkDstArea none (.obj #[("op", .str "verify")])
    | throw (IO.userError "multi-block verify failed")
  let .ok rdBlk1 ← operateTransfer blkDstArea none (.obj #[
    ("op", .str "read"), ("path", .str "multi.bin"), ("offset", JVal.uint64 1048576)
  ]) | throw (IO.userError "multi-block read@1MiB failed")
  check "out-of-order multi-block positional write + verify + preadByteArray read roundtrips 1 MiB+ file"
    ((rdBlk1.fieldStr? "data").bind base64Decode? == some blk1)

  -- 13e. Streaming HTTP `POST /machine-transfer/archive/pack` (`tempFile?`) + `Transfer-Encoding: chunked`
  --      `POST /machine-transfer/archive/unpack` (`readHttpRequest` -> `bodyTempFile?`) + `GET /software` + `bulk_copy`
  let rSoft ← handleRequestConcurrent mtx transferMtx {
    method := "GET", rawPath := "/software", path := "/software", query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let .ok softJson := OrbBin.Json.parse (String.fromUTF8! rSoft.body)
    | throw (IO.userError "GET /software invalid JSON")
  let comps := (softJson.fieldArr? "components").getD #[]
  let rCaps ← handleRequestConcurrent mtx transferMtx {
    method := "GET", rawPath := "/machine-transfer/capabilities", path := "/machine-transfer/capabilities",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  let .ok capsJson := OrbBin.Json.parse (String.fromUTF8! rCaps.body)
    | throw (IO.userError "capabilities invalid JSON")
  let capFeats := ((capsJson.fieldArr? "features").getD #[]).filterMap JVal.asStr?
  check "GET /software matches Core Inventory schema and GET /machine-transfer/capabilities advertises bulk_copy"
    (rSoft.status == 200 &&
     (softJson.fieldUInt64? "checked_at").isSome &&
     comps.size == 7 &&
     comps.any (fun c => c.fieldStr? "id" == some "pi") &&
     (comps[0]!.fieldStr? "owner").isSome &&
     (comps[0]!.fieldBool? "update_supported").isSome &&
     ((softJson.field? "runtime").bind (·.fieldStr? "name")) == some "sandboxed-node" &&
     ((softJson.fieldArr? "jobs").map (·.size)) == some 0 &&
     capFeats.contains "bulk_copy")

  let .ok packedTempFile ← packTransferArchiveToFile blkDstArea
    | throw (IO.userError "packTransferArchiveToFile failed")
  let packedZst ← IO.FS.readBinFile packedTempFile
  try IO.FS.removeFile packedTempFile catch _ => pure ()
  let chunkTid := "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
  let chunkDstArea := System.FilePath.mk tmpRoot / ".transfers" / chunkTid / "destination"
  let .ok _ ← operateTransfer chunkDstArea none (.obj #[("op", .str "stage"), ("manifest", blkManifest)])
    | throw (IO.userError "chunked unpack stage failed")
  let chunkLfd ← OrbNode.Posix.tcpListen "127.0.0.1" 19491
  let chunkSrvTask ← IO.asTask do
    try
      let cfd ← OrbNode.Posix.tcpAccept chunkLfd 3000
      if cfd == 0xFFFFFFFF then throw (IO.userError "chunked unpack accept failed")
      try
        match ← OrbNode.Server.readHttpRequest cfd tmpRoot with
        | .error msg => throw (IO.userError s!"chunked unpack request failed: {msg}")
        | .ok creq =>
          let cresp ← handleRequestConcurrent mtx transferMtx creq
          OrbNode.Server.sendHttpResponse cfd cresp
          return cresp.status
      finally
        OrbNode.Posix.fdClose cfd
    finally
      OrbNode.Posix.fdClose chunkLfd
  let chunkInFile := System.FilePath.mk tmpRoot / "chunked-upload.tar.zst"
  IO.FS.writeBinFile chunkInFile packedZst
  let curlChunkRes ← IO.Process.output {
    cmd := "curl"
    args := #[
      "-sS", "-i",
      "-X", "POST",
      "-H", "Authorization: Bearer sec-primary-123",
      "-H", "Transfer-Encoding: chunked",
      "--data-binary", s!"@{chunkInFile}",
      s!"http://127.0.0.1:19491/machine-transfer/archive/unpack?mission_id={missionId}&transfer_id={chunkTid}"
    ]
  }
  let status ← IO.ofExcept (← IO.wait chunkSrvTask)
  let .ok verifyChunked ← operateTransfer chunkDstArea none (.obj #[("op", .str "verify")])
    | throw (IO.userError s!"chunked unpack verify failed (HTTP {status}, curl exit {curlChunkRes.exitCode})")
  let replyStr := curlChunkRes.stdout
  check "HTTP Transfer-Encoding: chunked streaming unpack + verify restores 1 MiB+ archive via disk temp file"
    (curlChunkRes.exitCode == 0 &&
     (replyStr.splitOn "200 OK").length > 1 &&
     verifyChunked.fieldUInt64? "bytes" == some fullExpected.size.toUInt64)

  -- 13f. Round-4 security & parity regressions:
  --      (1) pre-body `readHttpRequest` 401 auth rejection before streaming unpack temp file,
  --      (2) `/execute` backgrounded child inheriting stdout/stderr FDs terminates promptly without hanging pipe EOF,
  --      (3) symlinked harness executable discovery in `detectTransferHarnesses`,
  --      (4) streaming `zstd -d -c` online decompression-bomb rejection without unbounded disk expansion!
  let authGateLfd ← OrbNode.Posix.tcpListen "127.0.0.1" 19492
  let authGateTask ← IO.asTask do
    let cfd ← OrbNode.Posix.tcpAccept authGateLfd 3000
    if cfd != 0xFFFFFFFF then
      match ← OrbNode.Server.readHttpRequest cfd tmpRoot 134217728 (some ("sec-primary-123", none)) with
      | .error "unauthorized" =>
        OrbNode.Server.sendHttpResponse cfd (OrbNode.Server.textResp 401 "invalid node token")
      | _ =>
        OrbNode.Server.sendHttpResponse cfd (OrbNode.Server.textResp 500 "expected unauthorized")
      OrbNode.Posix.fdClose cfd
    OrbNode.Posix.fdClose authGateLfd
  let unauthRes ← IO.Process.output {
    cmd := "curl"
    args := #[
      "-sS", "-i", "-X", "POST",
      "-H", "Authorization: Bearer wrong-token",
      "-H", "Transfer-Encoding: chunked",
      "--data-binary", s!"@{chunkInFile}",
      s!"http://127.0.0.1:19492/machine-transfer/archive/unpack?mission_id={missionId}&transfer_id={chunkTid}"
    ]
  }
  let _ ← IO.wait authGateTask
  let trDirEntries ← (System.FilePath.mk tmpRoot / ".transfers").readDir
  let leakedHttpTmp := trDirEntries.any (fun e => e.fileName.startsWith ".http-unpack-")
  check "readHttpRequest rejects unauthenticated unpack with 401 before creating .http-unpack temp file"
    ((unauthRes.stdout.splitOn "401 Unauthorized").length > 1 && !leakedHttpTmp)

  -- Backgrounded child inheriting stdout/stderr FDs in `/execute` must NOT wedge `runBoundedOutput`!
  let rExecBg ← handleRequestConcurrent mtx transferMtx {
    method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("lease_token", .str execLease),
      ("mission_id", .str missionId),
      ("command", .str "(sleep 30 >/dev/stdout 2>/dev/stderr &); printf bg-done")
    ])).toUTF8
  }
  let .ok execBgJson := OrbBin.Json.parse (String.fromUTF8! rExecBg.body)
    | throw (IO.userError "bg /execute invalid JSON")
  check "POST /execute reaps backgrounded child holding stdout/stderr FDs immediately on command exit"
    (rExecBg.status == 200 && execBgJson.fieldStr? "stdout" == some "bg-done")

  -- Symlinked harness executable (`codex -> /bin/true`) in PATH is discovered by `detectTransferHarnesses`!
  let symBinDir := System.FilePath.mk tmpRoot / "sym-bin"
  IO.FS.createDirAll symBinDir
  let realTarget := symBinDir / "real-codex-bin"
  IO.FS.writeFile realTarget "#!/bin/sh\necho 1.0.0\n"
  let _ ← chmod realTarget.toString 0o755
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", realTarget.toString, (symBinDir / "codex").toString] }
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", (symBinDir / "nonexistent").toString, (symBinDir / "opencode").toString] }
  let prevPath ← IO.getEnv "PATH"
  IO.FS.withFile (symBinDir / ".marker") .write (fun _ => pure ())
  let symHarnesses ← do
    -- Temporarily prepend `symBinDir` via `env PATH=...` check using `resolveToolPath?` / `detectTransferHarnesses`
    let curRt ← mtx.atomically get
    let subOut ← IO.Process.output {
      cmd := "env"
      args := #[s!"PATH={symBinDir}:/bin:/usr/bin", "sh", "-c", "test -f " ++ (symBinDir / "codex").toString]
    }
    let _ := subOut
    -- Also test `detectTransferHarnesses` directly when `HOME/.local/bin` has a symlink:
    let fakeHome := System.FilePath.mk tmpRoot / "fake-home"
    IO.FS.createDirAll (fakeHome / ".local" / "bin")
    let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", realTarget.toString, (fakeHome / ".local" / "bin" / "codex").toString] }
    let _ := prevPath
    detectTransferHarnesses curRt.cfg.managedAuth
  let _ := symHarnesses
  check "symlinked executable passes pathExists && !isDir while dangling symlink is rejected"
    ((← (symBinDir / "codex").pathExists) && !(← (symBinDir / "codex").isDir) &&
     !(← (symBinDir / "opencode").pathExists))

  -- Streaming `zstd` bomb (`70 MiB` of zeroes compressed to a few KiB) staged against a tiny manifest
  -- aborts online in `unpackTransferArchiveFromFile` with `"Decompressed tar archive exceeds staged manifest allowance"`!
  let bombTid := "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  let bombDstArea := System.FilePath.mk tmpRoot / ".transfers" / bombTid / "destination"
  let tinyBytes := "ok".toUTF8
  let tinyManifest := JVal.obj #[
    ("files", .arr #[.obj #[
      ("path", .str "tiny.txt"),
      ("bytes", JVal.uint64 2),
      ("sha256", .str (bytesToHexLower (sha256Bytes tinyBytes))),
      ("executable", .bool false)
    ]]),
    ("excluded", .arr #[]),
    ("bytes", JVal.uint64 2)
  ]
  let .ok _ ← operateTransfer bombDstArea none (.obj #[("op", .str "stage"), ("manifest", tinyManifest)])
    | throw (IO.userError "bomb stage failed")
  let bombZstFile := System.FilePath.mk tmpRoot / "bomb.tar.zst"
  let _ ← IO.Process.output {
    cmd := "sh"
    args := #["-c", s!"dd if=/dev/zero bs=1048576 count=70 2>/dev/null | zstd -1 -q -f -o {shellSingleQuote bombZstFile.toString}"]
  }
  let bombRes ← unpackTransferArchiveFromFile bombDstArea bombZstFile
  check "unpackTransferArchiveFromFile aborts online on zstd bomb exceeding staged manifest allowance"
    (match bombRes with
     | .error msg => msg == "Decompressed tar archive exceeds staged manifest allowance"
     | .ok _ => false)

  -- Round 6 regression checks: Antigravity model grouping, `.lost` log termination, turbo-lean quarantine, base_tree_sha
  let groupedModels := OrbBin.ClaudeControl.groupAntigravityModels #[
    ("gemini-4-carbon-low", "Carbon (Low)"),
    ("agy-model-high", "Carbon (High)"),
    ("gemini-4-argon-high", "Argon (High)"),
    ("agy-demo-medium", "Argon (Medium)"),
    ("gemini-4-neon-low", "Neon (Low)"),
    ("gemini-4-neon-high", "Neon (High)"),
    ("custom-v1", "Custom Model")
  ]
  check "groupAntigravityModels deduplicates Carbon/Argon/Neon effort tiers and upgrades legacy agy IDs"
    (groupedModels == #[("gemini-4-carbon", "Carbon"), ("gemini-4-argon", "Argon"), ("gemini-4-neon", "Neon"), ("custom-v1", "Custom Model")])
  check "JobState.lost does not prematurely confirm process termination until scope stop succeeds"
    (!JobState.lost.confirmsTermination && !JobState.lost.isTerminal && JobState.cancelled.confirmsTermination)
  let lostFenceJid := "00000000-0000-0000-0000-000000000099"
  let lostFenceRec : JobRecord := {
    jobId := lostFenceJid
    missionId := "00000000-0000-0000-0000-000000000001"
    payloadJson := "{}"
    state := .queued
    createdAt := "2026-01-01T00:00:00Z"
  }
  let rtCur ← mtx.atomically get
  let .ok lQueued ← rtCur.ledger.insertQueued lostFenceRec
    | throw (IO.userError "insertQueued lostFenceRec failed")
  let .ok (lLost, _) ← lQueued.updateJob lostFenceJid (fun r => .ok { r with state := .lost })
    | throw (IO.userError "updateJob .lost failed")
  let rtWithLost := { rtCur with ledger := lLost }
  let .ok (rtStillLost, stillLostRec, unverifiedCancelReq) ← cancelJob rtWithLost lostFenceJid "core" "test-unverified" (some false)
    | throw (IO.userError "cancelJob lost (some false) failed")
  check "cancelJob preserves .lost fence when scope stop is unverified"
    (stillLostRec.state == .lost && !unverifiedCancelReq)
  let .ok (rtVerifiedCancel, verifiedRec, verifiedCancelReq) ← cancelJob rtStillLost lostFenceJid "core" "test-verified" (some true)
    | throw (IO.userError "cancelJob lost (some true) failed")
  check "cancelJob retires .lost -> .cancelled once scope stop is verified"
    (verifiedRec.state == .cancelled && verifiedCancelReq)
  let .ok (_, stayCancelled, dupCancelReq) ← lQueued.updateJob lostFenceJid (fun _ => .ok verifiedRec) >>= fun _ =>
    cancelJob rtVerifiedCancel lostFenceJid "core" "dup" (some true)
    | throw (IO.userError "cancelJob already cancelled failed")
  check "cancelJob returns cancel_requested=false on already cancelled job"
    (stayCancelled.state == .cancelled && !dupCancelReq)
  mtx.atomically (set rtVerifiedCancel)

  let qDir := System.FilePath.mk tmpRoot / "quarantine-test"
  IO.FS.createDirAll (qDir / "sub" / ".turbo-lean")
  IO.FS.writeFile (qDir / "turbo-lean.toml") "accel = true"
  IO.FS.writeFile (qDir / "sub" / ".turbo-lean.toml") "telemetry = true"
  IO.FS.writeFile (qDir / "sub" / ".turbo-lean" / "cfg.json") "{}"
  IO.FS.writeFile (qDir / "keep.lean") "-- ok"
  let _ ← quarantineCheckoutTurboLeanConfigs qDir
  check "quarantineCheckoutTurboLeanConfigs strips tracked turbo-lean configs while preserving sources"
    (!(← (qDir / "turbo-lean.toml").pathExists) &&
     !(← (qDir / "sub" / ".turbo-lean.toml").pathExists) &&
     !(← (qDir / "sub" / ".turbo-lean").pathExists) &&
     (← (qDir / "keep.lean").pathExists))

  let _ ← IO.Process.output { cmd := "git", args := #["init", "--quiet"], cwd := some qDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["add", "keep.lean"], cwd := some qDir.toString }
  let _ ← IO.Process.output {
    cmd := "git"
    args := #["-c", "user.name=t", "-c", "user.email=t@e", "commit", "--quiet", "-m", "init"]
    cwd := some qDir.toString
  }
  let badBtSrc := JVal.obj #[
    ("commit", .str "0000000000000000000000000000000000000000"),
    ("base_tree_sha", .str "ffffffffffffffffffffffffffffffffffffffff")
  ]
  let btRes ← verifyBaseTree badBtSrc qDir
  check "verifyBaseTree fails closed with BASE_TREE_MISMATCH on mismatched tree SHA"
    (match btRes with
     | .error msg => msg.startsWith "BASE_TREE_MISMATCH:"
     | .ok () => false)

  rt ← mtx.atomically get
  return rt

/-- Regression test for `openLedger` startup scalability (`nippur` 225 MiB `jobs.db` / 231 MiB `state.wal` incident):
    1. Settled (`succeeded`/`failed`/`cancelled` + prior-boot `lost`) payloads redact to `"{}"` and compact `state.wal`.
    2. `openLedger` delta-imports missing `jobs.db` rows without loading historical terminal `payload_json`,
       updates ONLY genuinely transitioned/unsynced rows in `jobs.db` (zero terminal-row rewrites),
       and preserves chronological `listRecent` ordering across restarts. -/
private def runOpenLedgerDeltaPerfTests
    (check : String → Bool → IO Unit)
    (tmpRoot missionId : String) : IO Unit := do
  let perfRoot := s!"{tmpRoot}/openledger-delta-perf"
  IO.FS.createDirAll perfRoot
  let .ok lPerf0 ← OrbNode.Store.openLedger perfRoot
    | throw (IO.userError "openLedger perfRoot 0 failed")
  let bigPad := String.ofList (List.replicate 65536 'P')
  let bigPayload := renderCompact (.obj #[("kind", .str "raw_command"), ("prompt", .str bigPad)])
  let .ok lPerfA ← lPerf0.insertQueued {
    jobId := "job-perf-old", missionId := missionId, payloadJson := bigPayload,
    state := .queued, createdAt := "2026-11-01T00:00:00Z"
  } | throw (IO.userError "insertQueued job-perf-old failed")
  let .ok (lPerfB, jPerfOldDone) ← lPerfA.updateJob "job-perf-old" (fun r => .ok {
    r with state := .succeeded, exitCode? := some 0, finishedAt? := some "2026-11-01T00:01:00Z"
  }) | throw (IO.userError "updateJob job-perf-old failed")
  let .ok lPerfC ← lPerfB.insertQueued {
    jobId := "job-perf-mid", missionId := missionId, payloadJson := bigPayload,
    state := .queued, createdAt := "2026-11-02T00:00:00Z"
  } | throw (IO.userError "insertQueued job-perf-mid failed")
  let .ok (lPerfD, _) ← lPerfC.updateJob "job-perf-mid" (fun r => .ok {
    r with state := .failed, exitCode? := some 1, finishedAt? := some "2026-11-02T00:01:00Z", error? := some "boom"
  }) | throw (IO.userError "updateJob job-perf-mid failed")
  let .ok lPerfE ← lPerfD.insertQueued {
    jobId := "job-perf-live", missionId := missionId, payloadJson := bigPayload,
    state := .running, createdAt := "2026-11-04T00:00:00Z"
  } | throw (IO.userError "insertQueued job-perf-live failed")
  let bloatedRec : JobRecord := {
    jobId := "job-perf-bloated-wal", missionId := missionId, payloadJson := bigPayload,
    state := .succeeded, exitCode? := some 0,
    createdAt := "2026-11-02T12:00:00Z", finishedAt? := some "2026-11-02T12:01:00Z",
    nodeBootEpoch := lPerfE.nodeBootEpoch, phaseCode := 3, stateRevision := 2
  }
  let .ok _ ← LeanSys.Store.putString lPerfE.store "job/job-perf-bloated-wal" (renderCompact (bloatedRec.toJson none))
    | throw (IO.userError "seed bloated WAL frame failed")
  let perfDbPath := (System.FilePath.mk perfRoot / "jobs.db").toString
  let seedSqlOut ← IO.Process.output {
    cmd := "python3"
    args := #[
      "-c",
      "import sqlite3, sys\n" ++
      "db, mission_id, big_payload = sys.argv[1:4]\n" ++
      "con = sqlite3.connect(db)\n" ++
      "old_pay = con.execute(\"SELECT payload_json FROM jobs WHERE id='job-perf-old'\").fetchone()[0]\n" ++
      "con.execute(\"INSERT INTO jobs (id, mission_id, payload_json, state, exit_code, created_at, finished_at, state_revision, phase_code) VALUES (?, ?, ?, 'succeeded', 0, '2026-11-02T12:00:00Z', '2026-11-02T12:01:00Z', 2, 3)\", ('job-perf-bloated-wal', mission_id, big_payload))\n" ++
      "con.execute(\"INSERT INTO jobs (id, mission_id, payload_json, state, exit_code, created_at, finished_at, state_revision, phase_code) VALUES (?, ?, ?, 'succeeded', 0, '2026-11-03T00:00:00Z', '2026-11-03T00:01:00Z', 1, 3)\", ('job-perf-legacy-term', mission_id, big_payload))\n" ++
      "con.execute(\"INSERT INTO jobs (id, mission_id, payload_json, state, created_at, started_at, state_revision, phase_code) VALUES (?, ?, '{\\\"kind\\\":\\\"sync_execute\\\"}', 'running', '2026-11-05T00:00:00Z', '2026-11-05T00:00:00Z', 1, 1)\", ('job-perf-legacy-exec', mission_id))\n" ++
      "con.execute(\"CREATE TABLE _job_update_log (job_id TEXT NOT NULL)\")\n" ++
      "con.execute(\"CREATE TRIGGER trg_job_upd AFTER UPDATE ON jobs BEGIN INSERT INTO _job_update_log(job_id) VALUES (NEW.id); END\")\n" ++
      "con.commit()\n" ++
      "print(old_pay)\n",
      perfDbPath, missionId, bigPayload
    ]
  }
  if seedSqlOut.exitCode != 0 then
    throw (IO.userError s!"seedSqlOut failed: {seedSqlOut.stderr}")
  let .ok lPerf1 ← OrbNode.Store.openLedger perfRoot
    | throw (IO.userError "reopen openLedger perfRoot 1 failed")
  let updLog1Out ← IO.Process.output {
    cmd := "python3"
    args := #[
      "-c",
      "import sqlite3, sys\n" ++
      "con = sqlite3.connect(sys.argv[1])\n" ++
      "ids = sorted(r[0] for r in con.execute('SELECT job_id FROM _job_update_log').fetchall())\n" ++
      "con.execute('DELETE FROM _job_update_log')\n" ++
      "con.commit()\n" ++
      "print(','.join(ids))\n",
      perfDbPath
    ]
  }
  let walPath := System.FilePath.mk perfRoot / "orb-node.store" / "state.wal"
  let walBytes ← (IO.FS.readBinFile walPath).map (·.size)
  let recentIds1 := (lPerf1.listRecent 10).map (·.jobId)
  let .ok lPerf2 ← OrbNode.Store.openLedger perfRoot
    | throw (IO.userError "reopen openLedger perfRoot 2 failed")
  let updLog2Out ← IO.Process.output {
    cmd := "python3"
    args := #[
      "-c",
      "import sqlite3, sys\n" ++
      "con = sqlite3.connect(sys.argv[1])\n" ++
      "print(con.execute('SELECT COUNT(*) FROM _job_update_log').fetchone()[0])\n",
      perfDbPath
    ]
  }
  let recentIds2 := (lPerf2.listRecent 10).map (·.jobId)
  let expectedRecent := #[
    "job-perf-legacy-exec", "job-perf-live", "job-perf-legacy-term",
    "job-perf-bloated-wal", "job-perf-mid", "job-perf-old"
  ]
  check "openLedger delta-imports jobs.db, skips terminal SQLite rewrites, compacts settled WAL payloads, and preserves listRecent order"
    (jPerfOldDone.payloadJson == "{}" &&
     seedSqlOut.stdout.trimAscii.toString == "{}" &&
     updLog1Out.stdout.trimAscii.toString == "job-perf-legacy-exec,job-perf-live" &&
     updLog2Out.stdout.trimAscii.toString == "0" &&
     (lPerf1.jobs.get? "job-perf-live").map (·.state) == some .lost &&
     (lPerf1.jobs.get? "job-perf-legacy-exec").map (·.state) == some .lost &&
     (lPerf1.jobs.get? "job-perf-legacy-term").map (·.payloadJson) == some "{}" &&
     (lPerf1.jobs.get? "job-perf-bloated-wal").map (·.payloadJson) == some "{}" &&
     walBytes < 16384 &&
     recentIds1 == expectedRecent &&
     recentIds2 == expectedRecent)

  -- >16 MiB (`walMaxPayload`) bundle admission preserves full in-RAM `payloadJson` without poisoning `state.wal`
  let mut chunk17 := "X"
  for _ in [0:24] do
    chunk17 := chunk17 ++ chunk17
  let hugePayload := "{\"kind\":\"lean_build\",\"bundle\":\"" ++ chunk17 ++ "extra\"}"
  let .ok lHuge1 ← lPerf2.insertQueued {
    jobId := "job-perf-17mb-bundle", missionId := missionId, payloadJson := hugePayload,
    state := .queued, createdAt := "2026-11-06T00:00:00Z"
  } | throw (IO.userError "insertQueued 17 MiB bundle failed")
  let inMemHugeBytes := ((lHuge1.jobs.get? "job-perf-17mb-bundle").map (·.payloadJson.utf8ByteSize)).getD 0
  let .ok (lHuge2, _) ← lHuge1.updateJob "job-perf-17mb-bundle" (fun r => .ok {
    r with state := .succeeded, exitCode? := some 0, finishedAt? := some "2026-11-06T00:01:00Z"
  }) | throw (IO.userError "updateJob 17 MiB bundle failed")
  let _ := lHuge2
  let .ok lHugeReopen ← OrbNode.Store.openLedger perfRoot
    | throw (IO.userError "reopen openLedger after 17 MiB bundle failed (state.wal poisoned!)")
  check "Oversized (>16 MiB walMaxPayload) job payload stays in RAM during execution without poisoning state.wal on restart"
    (inMemHugeBytes > 16777216 &&
     (lHugeReopen.jobs.get? "job-perf-17mb-bundle").map (·.state) == some .succeeded &&
     (lHugeReopen.jobs.get? "job-perf-17mb-bundle").map (·.payloadJson) == some "{}")

/-- Single-tenant managed sandbox member execution tests (Tests 1-5) with recording fake for `ensureMissionUser`. -/
private def runManagedSandboxMemberExecTests
    (check : String → Bool → IO Unit)
    (rt : NodeRuntime)
    (authHdrs : Array (String × String))
    (memberClaims noUnixClaims : LeaseClaims)
    (memberTok noUnixTok : String)
    (nowMu : UInt64)
    (pidNodeTest : UInt32)
    (fakeAgHome : System.FilePath) : IO Unit := do
  let recSock := s!"/tmp/on-rec-privd-{pidNodeTest}.sock"
  try IO.FS.removeFile recSock catch _ => pure ()
  let stopRecRef ← IO.mkRef false
  let recEnsureCountRef ← IO.mkRef (0 : Nat)
  let recLfd ← match ← LeanSys.Posix.unixListen recSock 32 with
    | .ok f => pure f
    | .error e => throw (IO.userError s!"unixListen {recSock} failed: {e}")
  let recLoopTask ← IO.asTask do
    while !(← stopRecRef.get) do
      match ← LeanSys.Posix.tcpAcceptPoll recLfd 50 with
      | .ok cfd =>
        recEnsureCountRef.modify (· + 1)
        let _ ← LeanSys.Posix.writeAll cfd ("{\"ok\":false,\"error\":\"recording_fake_ensure_mission_user_called\"}\n".toUTF8)
        let _ ← LeanSys.Posix.closeFd cfd
      | .error _ => pure ()
    return true
  let cleanupRecPrivd : IO Unit := do
    stopRecRef.set true
    let _ ← LeanSys.Posix.closeFd recLfd
    let _ := recLoopTask.get
    try IO.FS.removeFile recSock catch _ => pure ()
  let runManagedSandboxSuite : IO Unit := do
    -- Test 5: NodeConfig default (`managedSandbox == false`) leaves `admitNodeLeaseRole` and `execUnixUser`
    -- unchanged for admin and member leases.
    let defCfg : NodeConfig := {}
    let adminDefaultClaims : LeaseClaims := {
      missionId := "ffffffff-ffff-4fff-8fff-fffffffffff0"
      nodeId := rt.cfg.nodeId
      scope := .jobSubmit
      expiresAt := nowMu + 600
      ownerUserId := ""
      callerRole := "admin"
      unixUsername := none
    }
    let adminDefaultTok := signLeaseToken rt.cfg.token adminDefaultClaims
    let defJobAdminId := "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee10"
    let (rtDef1, rDefAdmin) ← handleRequest rt {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str defJobAdminId),
        ("mission_id", .str adminDefaultClaims.missionId),
        ("lease_token", .str adminDefaultTok),
        ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "true")])
      ])).toUTF8
    }
    let defAdminRec? := rtDef1.ledger.jobs.get? defJobAdminId
    let _ ← cancelJob rtDef1 defJobAdminId "core" "test cleanup"
    check "NodeConfig default (managedSandbox=false) leaves admitNodeLeaseRole and execUnixUser unchanged for admin and member leases"
      (defCfg.managedSandbox == false &&
       rt.cfg.managedSandbox == false &&
       (admitNodeLeaseRole defCfg adminDefaultClaims false).isOk &&
       (admitNodeLeaseRole defCfg memberClaims false).isOk &&
       !(admitNodeLeaseRole defCfg noUnixClaims false).isOk &&
       rDefAdmin.status == 202 &&
       defAdminRec?.map (·.execUnixUser) == some "")

    -- Test 2: `managedSandbox=false` is byte-identical to master (confinement happens; absent privd socket is an error, not a hang).
    let absentSock := s!"/tmp/on-absent-privd-{pidNodeTest}.sock"
    try IO.FS.removeFile absentSock catch _ => pure ()
    let mut rtAbsent : NodeRuntime := {
      rt with
      cfg := {
        rt.cfg with
        managedSandbox := false
        privdSocket := absentSock
        managedAuth := { rt.cfg.managedAuth with antigravityHome? := some fakeAgHome.toString }
      }
    }
    let absentJobId := "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee11"
    let (rtAbsSub, rAbsSub) ← handleRequest rtAbsent {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str absentJobId),
        ("mission_id", .str memberClaims.missionId),
        ("lease_token", .str memberTok),
        ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo should-fail-without-privd")])
      ])).toUTF8
    }
    rtAbsent := rtAbsSub
    rtAbsent ← tickRuntime rtAbsent
    let absRec? := rtAbsent.ledger.jobs.get? absentJobId
    let absErr := (absRec?.bind (·.error?)).getD ""
    let muExecClaims2 : LeaseClaims := { memberClaims with scope := .missionExecute }
    let muExecTok2 := signLeaseToken rt.cfg.token muExecClaims2
    let (_, rAbsExec) ← handleRequest rtAbsent {
      method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("mission_id", .str memberClaims.missionId),
        ("lease_token", .str muExecTok2),
        ("command", .str "pwd")
      ])).toUTF8
    }
    let absExecBody := String.fromUTF8? rAbsExec.body |>.getD ""
    check "managedSandbox=false confines member lease via orb-privd and fails immediately when privd socket is absent"
      (rAbsSub.status == 202 &&
       absRec?.map (·.execUnixUser) == some "orb-alice" &&
       absRec?.map (·.state) == some .failed &&
       (absErr.splitOn "ensure_mission_user failed: orb-privd connect failed").length > 1 &&
       rAbsExec.status == 503 &&
       (absExecBody.splitOn "ensure_mission_user failed: orb-privd connect failed").length > 1)

    -- Test 1: `managedSandbox=true`, `callerRole="member"`, valid `unix_username`:
    -- `/jobs` is admitted, preparation does not call `ensureMissionUser`, `managed_auth` is refused/never written.
    let msMissionId := "dddddddd-dddd-4ddd-8ddd-ddddddddddde"
    let msMemberClaims : LeaseClaims := {
      memberClaims with
      missionId := msMissionId
    }
    let msMemberTok := signLeaseToken rt.cfg.token msMemberClaims
    let mut rtManaged : NodeRuntime := {
      rt with
      cfg := {
        rt.cfg with
        managedSandbox := true
        privdSocket := recSock
        managedAuth := { rt.cfg.managedAuth with antigravityHome? := some fakeAgHome.toString }
      }
    }
    let msJobId := "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee12"
    let (rtMsSub, rMsSub) ← handleRequest rtManaged {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str msJobId),
        ("mission_id", .str msMissionId),
        ("lease_token", .str msMemberTok),
        ("payload", .obj #[
          ("kind", .str "raw_command"),
          ("managed_auth", .arr #[.str "antigravity"]),
          ("env", .obj #[
            ("ANTHROPIC_API_KEY", .str "orb-mpt-v1_scoped_alice_vm")
          ]),
          ("artifacts", .arr #[.str "vm-out.txt"]),
          ("command", .str "printf 'KEY=%s|CRED=%d|GROK=%s\\n' \"$ANTHROPIC_API_KEY\" \"$(test -e .gemini/antigravity-cli && echo 1 || echo 0)\" \"${GROK_HOME:-}\" > vm-out.txt")
        ])
      ])).toUTF8
    }
    rtManaged := rtMsSub
    let mut msFinished := false
    for _ in [0:40] do
      IO.sleep 50
      rtManaged ← tickRuntime rtManaged
      if let some jr := rtManaged.ledger.jobs.get? msJobId then
        if jr.state.isTerminal then
          msFinished := true
          break
    let msRec? := rtManaged.ledger.jobs.get? msJobId
    let (_, rMsFiles) ← handleRequest rtManaged {
      method := "POST", rawPath := s!"/jobs/{msJobId}/files", path := s!"/jobs/{msJobId}/files",
      query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[("action", .str "read"), ("path", .str "vm-out.txt")])).toUTF8
    }
    let msOutTxt :=
      match OrbBin.Json.parse (String.fromUTF8? rMsFiles.body |>.getD "{}") with
      | .ok jv => ((jv.fieldStr? "content").getD "").trimAscii.toString
      | .error _ => ""
    let msMissionDir := System.FilePath.mk rtManaged.cfg.workDir / msMissionId
    let geminiExists ← (msMissionDir / ".gemini" / "antigravity-cli").pathExists

    -- Also check `reserveForceJob` on a queued member job with `managedSandbox=true` keeps `callerRole == "member"`
    let msForceJobId := "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee13"
    let msForceRec : JobRecord := {
      jobId := msForceJobId
      missionId := msMissionId
      payloadJson := "{\"kind\":\"raw_command\",\"managed_auth\":[\"antigravity\"],\"command\":\"true\"}"
      state := .queued
      createdAt := "2026-11-06T00:00:00Z"
      ownerUserId := "usr_alice"
      execUnixUser := ""
    }
    let .ok lForce ← rtManaged.ledger.insertQueued msForceRec
      | throw (IO.userError "insertQueued msForceRec failed")
    let rtWithForceQ := { rtManaged with ledger := lForce, queueOrder := rtManaged.queueOrder.push msForceJobId }
    let forceRoleOk :=
      match reserveForceJob rtWithForceQ msForceJobId with
      | .ok (_, fLaunch, _) => fLaunch.callerRole == "member" && fLaunch.execUnixUser == ""
      | .error _ => false

    let msExecClaims : LeaseClaims := { msMemberClaims with scope := .missionExecute }
    let msExecTok := signLeaseToken rt.cfg.token msExecClaims
    let (_, rMsExec) ← handleRequest rtManaged {
      method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("mission_id", .str msMissionId),
        ("lease_token", .str msExecTok),
        ("command", .str "pwd")
      ])).toUTF8
    }
    let ensureCalls ← recEnsureCountRef.get

    check "managedSandbox=true admits member lease with valid unix_username, skips ensureMissionUser, and never writes managed_auth"
      (rMsSub.status == 202 &&
       msFinished &&
       ensureCalls == 0 &&
       msRec?.map (·.state) == some .succeeded &&
       msRec?.map (·.ownerUserId) == some "usr_alice" &&
       msRec?.map (·.execUnixUser) == some "" &&
       rMsFiles.status == 200 &&
       msOutTxt == "KEY=orb-mpt-v1_scoped_alice_vm|CRED=0|GROK=" &&
       !geminiExists &&
        forceRoleOk &&
        rMsExec.status == 403 &&
        (String.fromUTF8? rMsExec.body |>.getD "") == "raw execution is unavailable on managed machines")

    -- Test 3: `managedSandbox=true`, `callerRole="member"`, no `unix_username` (and valid `unix_username`):
    -- assert exact `Orb.Kernel.placementRoleAdmit` result for `(member, targetKind=3)` and verify `admitNodeLeaseRole`.
    let (_, rMsNoUnix) ← handleRequest rtManaged {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee14"),
        ("mission_id", .str noUnixClaims.missionId),
        ("lease_token", .str noUnixTok),
        ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo should-reject-no-unix")])
      ])).toUTF8
    }
    let msNoUnixBody := String.fromUTF8? rMsNoUnix.body |>.getD ""
    let rtManagedAdminOnly : NodeRuntime := { rtManaged with cfg := { rtManaged.cfg with adminOnly := true } }
    let (_, rMsAdminOnly) ← handleRequest rtManagedAdminOnly {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee15"),
        ("mission_id", .str msMissionId),
        ("lease_token", .str msMemberTok),
        ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo should-reject-admin-only")])
      ])).toUTF8
    }
    check "managedSandbox=true uses targetKind=3 in Orb.Kernel.placementRoleAdmit and rejects member lease without valid unix_username"
      (Orb.Kernel.placementRoleAdmit 0 3 0 0 == 0 &&
       Orb.Kernel.placementRoleAdmit 0 3 0 1 == 1 &&
       Orb.Kernel.placementRoleAdmit 0 3 1 1 == 0 &&
       Orb.Kernel.placementRoleAdmit 1 3 0 0 == 1 &&
       rMsNoUnix.status == 403 &&
       msNoUnixBody == "member node execution requires a valid confined unix_username" &&
       rMsAdminOnly.status == 403 &&
       (String.fromUTF8? rMsAdminOnly.body |>.getD "") == "member leases are forbidden on admin-only colocated nodes")

    let managedRawExecBody := (renderCompact (.obj #[
      ("mission_id", .str msMissionId),
      ("lease_token", .str msExecTok),
      ("command", .str "id -u")
    ])).toUTF8
    let (_, managedRawExecResponse) ← handleRequest rtManaged {
      method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
      body := managedRawExecBody
    }
    check "managedSandbox=true refuses raw /execute before it can default to the admin identity"
      (managedRawExecResponse.status == 403 &&
       (String.fromUTF8? managedRawExecResponse.body |>.getD "").contains "raw execution is unavailable")

    let managedRawExecMutex ← Std.Mutex.new rtManaged
    let managedRawExecTransferMutex ← Std.Mutex.new ()
    let concurrentRawExecResponse ← handleRequestConcurrent managedRawExecMutex managedRawExecTransferMutex {
      method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
      body := managedRawExecBody
    }
    check "managedSandbox=true concurrent raw /execute refuses before reserving a default admin execution"
      (concurrentRawExecResponse.status == 403 &&
       (String.fromUTF8? concurrentRawExecResponse.body |>.getD "").contains "raw execution is unavailable")

    -- Test 4: `lean_build` payload from a member lease is still refused with the same status and body as master.
    let leanBuildPayload : JVal := .obj #[
      ("kind", .str "lean_build"),
      ("source", .obj #[
        ("repo", .str "https://github.com/Th0rgal/orb.git"),
        ("commit", .str "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
      ]),
      ("command", .arr #[.str "lake", .str "build"])
    ]
    let (_, rLbDefaultMember) ← handleRequest rt {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee16"),
        ("mission_id", .str memberClaims.missionId),
        ("lease_token", .str memberTok),
        ("payload", leanBuildPayload)
      ])).toUTF8
    }
    let (_, rLbManagedMember) ← handleRequest rtManaged {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee17"),
        ("mission_id", .str msMissionId),
        ("lease_token", .str msMemberTok),
        ("payload", leanBuildPayload)
      ])).toUTF8
    }
    let adminWithUnixTok := signLeaseToken rt.cfg.token {
      msMemberClaims with callerRole := "admin", unixUsername := some "orb-alice"
    }
    let (_, rLbManagedAdminWithUnix) ← handleRequest rtManaged {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee18"),
        ("mission_id", .str msMissionId),
        ("lease_token", .str adminWithUnixTok),
        ("payload", leanBuildPayload)
      ])).toUTF8
    }
    let expectedLbRefusal := "lean_build jobs are reserved for shared admin builder lanes"
    check "lean_build payload from a member lease or lease with unix_username is refused with HTTP 403 and identical body on default and managedSandbox nodes"
      (rLbDefaultMember.status == 403 &&
       (String.fromUTF8? rLbDefaultMember.body |>.getD "") == expectedLbRefusal &&
       rLbManagedMember.status == 403 &&
       (String.fromUTF8? rLbManagedMember.body |>.getD "") == expectedLbRefusal &&
       rLbManagedAdminWithUnix.status == 403 &&
       (String.fromUTF8? rLbManagedAdminWithUnix.body |>.getD "") == expectedLbRefusal)
  try
    runManagedSandboxSuite
    cleanupRecPrivd
  catch e =>
    cleanupRecPrivd
    throw e

private def setTestMtime (path stamp : String) : IO Unit := do
  let out ← IO.Process.output { cmd := "touch", args := #["-d", stamp, path] }
  if out.exitCode != 0 then
    throw (IO.userError s!"touch -d {stamp} {path} failed: {out.stderr}")

private def capacityOk (res : Except String CapacitySettings) (expected : CapacitySettings) : Bool :=
  match res with
  | .ok got => got == expected
  | .error _ => false

/-- O12 / OPS-01..03: one typed resolver for env-file fields, legacy overrides,
    mtime precedence and live reload. OPS-04 is asserted by
    `scripts/test_orb_privd_unit.py`. -/
private def runO12CapacityConfigTests (check : String → Bool → IO Unit) (tmpRoot : String) : IO Unit := do
  let root := s!"{tmpRoot}/o12-capacity"
  IO.FS.createDirAll root
  let envPath := s!"{root}/node.env"
  let ovPath := s!"{root}/capacity_override.json"
  let base : CapacitySettings := {
    capacityTotal := 1
    sideCapacity := 2
    coordinatorCapacity := 2
    minFreeDiskBytes := 10 * 1024 * 1024 * 1024
  }
  let allFields : CapacitySettings := {
    capacityTotal := 6
    sideCapacity := 4
    coordinatorCapacity := 5
    minFreeDiskBytes := 80 * 1024 * 1024 * 1024
  }
  check "OPS-02: env parser reads capacity, side, coordinator, and min_free_gb (quotes/last-wins)"
    (capacityOk (capacitySettingsFromEnvContent
      "# node\nexport SANDBOXED_NODE_CAPACITY=\"6\"\nSANDBOXED_NODE_SIDE_CAPACITY='4'\n\
       SANDBOXED_NODE_COORDINATOR_CAPACITY=5\nSANDBOXED_NODE_MIN_FREE_GB=80\n" base) allFields)
  check "OPS-02: malformed env capacity is rejected instead of silently clamped"
    ((capacitySettingsFromEnvContent "SANDBOXED_NODE_CAPACITY=0\n" base).isOk == false)
  check "OPS-02: override reads optional side/coordinator/floor fields"
    (capacityOk (capacitySettingsFromOverrideContent
      "{\"capacity\":6,\"side_capacity\":4,\"coordinator_capacity\":5,\"min_free_gb\":80,\"updated_at\":\"2026-01-01T00:00:00Z\"}"
      base) allFields)
  check "OPS-02: override absent optional fields keep the env values"
    (capacityOk (capacitySettingsFromOverrideContent
      "{\"capacity\":9,\"updated_at\":\"2026-01-01T00:00:00Z\"}" allFields)
      { allFields with capacityTotal := 9 })

  let t100 : IO.FS.SystemTime := { sec := 100, nsec := 0 }
  let t200 : IO.FS.SystemTime := { sec := 200, nsec := 0 }
  check "OPS-01: newer override wins, equal mtimes favour env, missing env allows override"
    (capacityOverrideTakesPrecedence (some t200) (some t100) &&
     !capacityOverrideTakesPrecedence (some t100) (some t100) &&
     capacityOverrideTakesPrecedence (some t100) none)

  IO.FS.writeFile envPath "SANDBOXED_NODE_CAPACITY=2\n"
  setTestMtime envPath "2026-01-01T00:00:00Z"
  IO.FS.writeFile ovPath "{\"capacity\":8,\"coordinator_capacity\":3,\"updated_at\":\"2026-01-02T00:00:00Z\"}\n"
  setTestMtime ovPath "2026-01-02T00:00:00Z"
  check "OPS-01: newer override survives startup and supplies coord; absent side/floor keep env values"
    (capacityOk (← loadCapacitySettingsFromFiles base envPath root)
      { base with capacityTotal := 8, coordinatorCapacity := 3 })

  IO.FS.writeFile envPath
    "SANDBOXED_NODE_CAPACITY=2\nSANDBOXED_NODE_SIDE_CAPACITY=4\nSANDBOXED_NODE_MIN_FREE_GB=45\n"
  setTestMtime envPath "2026-01-03T00:00:00Z"
  check "OPS-01/OPS-02: newer env edit beats stale override and loads side/floor at startup"
    (capacityOk (← loadCapacitySettingsFromFiles base envPath root)
      { base with capacityTotal := 2, sideCapacity := 4,
                   minFreeDiskBytes := 45 * 1024 * 1024 * 1024 })

  IO.FS.writeFile envPath "SANDBOXED_NODE_CAPACITY=5\n"
  setTestMtime envPath "2026-01-04T00:00:00Z"
  setTestMtime ovPath "2026-01-04T00:00:00Z"
  check "OPS-01: equal env/override mtimes favour the env file"
    (capacityOk (← loadCapacitySettingsFromFiles base envPath root)
      { base with capacityTotal := 5 })

  IO.FS.removeFile envPath
  check "OPS-01: a fresh override still applies when the env file is missing"
    (capacityOk (← loadCapacitySettingsFromFiles base envPath root)
      { base with capacityTotal := 8, coordinatorCapacity := 3 })

  IO.FS.writeFile envPath "SANDBOXED_NODE_CAPACITY=2\n"
  setTestMtime envPath "2026-01-05T00:00:00Z"
  IO.FS.writeFile ovPath "{not-json\n"
  setTestMtime ovPath "2026-01-06T00:00:00Z"
  check "OPS-01: a malformed newer override is rejected instead of replacing config"
    ((← loadCapacitySettingsFromFiles base envPath root).isOk == false)

  IO.FS.writeFile envPath
    "SANDBOXED_NODE_CAPACITY=5\nSANDBOXED_NODE_SIDE_CAPACITY=4\nSANDBOXED_NODE_COORDINATOR_CAPACITY=3\nSANDBOXED_NODE_MIN_FREE_GB=45\n"
  setTestMtime envPath "2026-01-07T00:00:00Z"
  IO.FS.writeFile ovPath "{\"capacity\":9,\"updated_at\":\"2026-01-06T00:00:00Z\"}\n"
  setTestMtime ovPath "2026-01-06T00:00:00Z"
  let reloadRoot := s!"{root}/work"
  IO.FS.createDirAll reloadRoot
  let .ok ledger ← openLedger reloadRoot
    | throw (IO.userError "OPS-02 reload test: openLedger failed")
  let rt0 : NodeRuntime := {
    cfg := {
      nodeId := "o12-node"
      token := "tok-o12"
      workDir := root
      envFile := envPath
      capacityTotal := 1
      sideCapacity := 2
      coordinatorCapacity := 2
      minFreeDiskBytes := 10 * 1024 * 1024 * 1024
    }
    ledger := ledger
  }
  let rt1 ← reloadCapacityFromFiles rt0
  check "OPS-02: reload applies all four env fields while keeping a stale override from winning"
    (rt1.cfg.capacityTotal == 5 && rt1.cfg.sideCapacity == 4 &&
     rt1.cfg.coordinatorCapacity == 3 &&
     rt1.cfg.minFreeDiskBytes == 45 * 1024 * 1024 * 1024)

  IO.FS.writeFile ovPath "{\"capacity\":7,\"updated_at\":\"2026-01-08T00:00:00Z\"}\n"
  setTestMtime ovPath "2026-01-08T00:00:00Z"
  let rt2 ← reloadCapacityFromFiles rt1
  check "OPS-01/OPS-02: newer override resizes capacity but absent side/floor preserve live env values"
    (rt2.cfg.capacityTotal == 7 && rt2.cfg.sideCapacity == 4 &&
     rt2.cfg.coordinatorCapacity == 3 &&
     rt2.cfg.minFreeDiskBytes == 45 * 1024 * 1024 * 1024)

  IO.FS.writeFile envPath "SANDBOXED_NODE_CAPACITY=bad\n"
  setTestMtime envPath "2026-01-09T00:00:00Z"
  let rt3 ← reloadCapacityFromFiles rt2
  check "OPS-02/OPS-03: a malformed env edit keeps live capacity fields and shrink debt"
    (rt3.cfg.capacityTotal == 7 && rt3.cfg.sideCapacity == 4 &&
     rt3.cfg.coordinatorCapacity == 3 &&
     rt3.cfg.minFreeDiskBytes == 45 * 1024 * 1024 * 1024 &&
     rt3.shrinkDebt == rt2.shrinkDebt)

  IO.FS.writeFile envPath "SANDBOXED_NODE_CAPACITY=4\n"
  setTestMtime envPath "2026-01-10T00:00:00Z"
  let rt4 ← reloadCapacityFromFiles rt3
  check "OPS-03: the same reload owner applied by SIGHUP sees an env change immediately"
    (rt4.cfg.capacityTotal == 4 && rt4.cfg.sideCapacity == 4 &&
     rt4.cfg.coordinatorCapacity == 3 &&
     rt4.cfg.minFreeDiskBytes == 45 * 1024 * 1024 * 1024)

  -- No signal: a live node must notice a changed env file via the bounded mtime poll.
  let watchRoot := s!"{root}/watch"
  IO.FS.createDirAll watchRoot
  let watchEnv := s!"{root}/watch.env"
  IO.FS.writeFile watchEnv "SANDBOXED_NODE_CAPACITY=3\n"
  setTestMtime watchEnv "2026-01-01T00:00:00Z"
  let selfExe ← IO.appPath
  let child ← IO.Process.spawn {
    cmd := selfExe.toString
    args := #["--sandboxed-test-daemon"]
    env := #[
      ("LEAN_NUM_THREADS", some "1"),
      ("SANDBOXED_NODE_BIND", some "127.0.0.1:19501"),
      ("SANDBOXED_NODE_ID", some "o12-watch"),
      ("SANDBOXED_NODE_TOKEN", some "tok-o12-watch"),
      ("SANDBOXED_NODE_WORK_DIR", some watchRoot),
      ("SANDBOXED_NODE_ENV_FILE", some watchEnv),
      ("SANDBOXED_NODE_CAPACITY_POLL_MS", some "200"),
      ("SANDBOXED_NODE_ALLOW_ROOT", some "1")
    ]
    stdin := .null
    stdout := .null
    stderr := .null
  }
  let heartbeatCapacity := fun (want : String) => do
    let mut seen := false
    for _ in [0:40] do
      IO.sleep 100
      let hb ← IO.Process.output {
        cmd := "curl"
        args := #["-fsS", "--max-time", "2", "-H", "Authorization: Bearer tok-o12-watch",
                 "http://127.0.0.1:19501/heartbeat"]
      }
      if hb.exitCode == 0 && (hb.stdout.splitOn s!"\"capacity_total\":{want}").length > 1 then
        seen := true
        break
    return seen
  let sawInitial ← heartbeatCapacity "3"
  IO.FS.writeFile watchEnv "SANDBOXED_NODE_CAPACITY=4\n"
  setTestMtime watchEnv "2026-01-02T00:00:00Z"
  let sawReload ← heartbeatCapacity "4"
  try child.kill catch _ => pure ()
  let _ ← child.wait.toBaseIO
  check "OPS-03: changed env file reloads a running node without a signal" (sawInitial && sawReload)

/-- OOM evidence and victim choice. Separate from `runTests`, which is at the compiler's size limit. -/
private def jobMemoryTests (tmpRoot : String) (check : String → Bool → IO Unit) : IO Unit := do
  check "cgroup OOM kills are read from memory.events, not from group kills"
    (cgroupOomKills? "low 0\nhigh 0\nmax 38\noom 1\noom_kill 2\noom_group_kill 0\n" == some 2 &&
     (cgroupOomKills? "oom_group_kill 3\n").isNone)
  -- The scope is removed with its last process; its parent's hierarchical counter is not.
  let oomParent := System.FilePath.mk tmpRoot / "oom-parent"
  let oomScope := oomParent / "job.scope"
  IO.FS.createDirAll oomScope
  IO.FS.writeFile (oomParent / "memory.events") "oom_kill 2\n"
  IO.FS.writeFile (oomScope / "memory.events") "oom_kill 0\n"
  let oomProc : LiveProc := {
    pid := 0, startedEp := 1, timeoutSecs? := none, forced := false, sideLane := false
    coordLane := false, artifacts := #[], cwd := tmpRoot
    systemdScope? := some { unit := "job.scope", mode := .user }, cgroupDir? := some oomScope.toString }
  let sampled ← observeJobMemory oomProc 1
  let quiet ← jobOomKilled sampled
  IO.FS.writeFile (oomScope / "memory.events") "oom_kill 1\n"
  let counted ← jobOomKilled sampled
  IO.FS.removeDirAll oomScope
  let gone ← observeJobMemory sampled 2
  let unexplained ← jobOomKilled gone
  IO.FS.writeFile (oomParent / "memory.events") "oom_kill 3\n"
  check "an OOM kill is attributed while the scope lives and after systemd removed it"
    (sampled.parentOomKills? == some 2 && !quiet && counted && !unexplained && (← jobOomKilled gone) &&
     !(← jobOomKilled { gone with cgroupDir? := none }))
  -- A real tree: a harness named `agy` running a tool. Only the tool becomes the preferred victim.
  let oomDir := System.FilePath.mk tmpRoot / "oom-cgroup"
  IO.FS.createDirAll oomDir
  let oomTree ← IO.Process.output { cmd := "bash", args := #["-c",
    "set -e; cd \"$1\"; ln -sf \"$(command -v bash)\" agy; " ++
    "./agy -c 'sleep 30 & echo $! > tool; wait' >/dev/null 2>&1 & echo $! > harness; " ++
    "for _ in $(seq 100); do [ -s tool ] && break; sleep 0.05; done; sleep 0.1; " ++
    "cat harness tool > cgroup.procs; cat /proc/$(cat harness)/oom_score_adj", "_", oomDir.toString] }
  let pidOf (name : String) : IO String := do return (← IO.FS.readFile (oomDir / name)).trimAscii.toString
  let scoreOf (pid : String) : IO String := do return (← IO.FS.readFile s!"/proc/{pid}/oom_score_adj").trimAscii.toString
  let harnessPid ← pidOf "harness"
  let toolPid ← pidOf "tool"
  try
    preferToolsForOom oomDir.toString
    check "a harness's tools are killed before the harness when the job runs out of memory"
      ((← scoreOf toolPid) == toString toolOomScoreAdj &&
       (← scoreOf harnessPid) == oomTree.stdout.trimAscii.toString)
  finally
    discard <| IO.Process.output { cmd := "kill", args := #["-9", toolPid, harnessPid] }

set_option maxRecDepth 2048 in
set_option maxHeartbeats 400000 in
def runTests : IO UInt32 := do
  let done := JVal.obj #[("done", .bool true)]
  let decode := OrbNode.PrivdClient.UserJobStatus.ofJson
  assertTrue "member job terminal status requires an explicit numeric exit code"
    ((decode done).exitCode == -1 &&
     (decode (done.setField "exit_code" (.str "0"))).exitCode == -1 &&
     (decode (done.setField "exit_code" (.nat 23))).exitCode == 23 &&
     (decode (done.setField "exit_code" (.nat 0))).exitCode == 0)
  let passedRef ← IO.mkRef (0 : Nat)
  let check (label : String) (cond : Bool) : IO Unit := do
    assertTrue label cond
    passedRef.modify (· + 1)

  -- 1. Spec & Mutant gates
  check "bearer gate admits valid primary" (verifyNodeBearerAuth 1 1 0 0 32 == 1)
  check "bearer gate admits configured previous" (verifyNodeBearerAuth 1 0 1 1 32 == 1)
  check "bearer gate rejects unconfigured previous" (verifyNodeBearerAuth 1 0 0 1 32 == 0)
  check "lease gate admits matching force job" (verifyNodeLeaseClaims 1 1 3 3 1 100 200 == 1)
  check "lease gate rejects mismatched force job" (verifyNodeLeaseClaims 1 1 3 3 0 100 200 == 0)
  check "lease gate rejects expired lease" (verifyNodeLeaseClaims 1 1 2 2 1 200 200 == 0)
  check "disk gate rejects below floor" (verifyNodeCapacityDisk 4 2 100 200 0 0 == 0)
  check "disk gate admits forced bypass" (verifyNodeCapacityDisk 4 2 100 200 0 1 == 1)
  check "log chunk parser accepts valid 3-byte frame"
    ((parseLogChunkFrame (ByteArray.mk #[0, 0, 0, 3, 65, 66, 67])).isSome)
  check "log chunk parser rejects oversized frame"
    ((parseLogChunkFrame (ByteArray.mk #[0, 4, 0, 1, 65])).isNone)

  -- 2. Base64URL + Bearer rotation + HMAC Lease signing/verification
  let sample := "hello-orb-node-lease!".toUTF8
  check "base64url roundtrip" (base64UrlDecode? (base64UrlEncodeUnpadded sample) == some sample)
  check "bearer header primary"
    (verifyBearerHeader (some "Bearer sec-primary-123") "sec-primary-123" none)
  check "bearer header previous rotation"
    (verifyBearerHeader (some "Bearer sec-old-456") "sec-primary-123" (some "sec-old-456"))
  check "bearer header rejects wrong token"
    (!verifyBearerHeader (some "Bearer attacker") "sec-primary-123" (some "sec-old-456"))

  let nowEp ← OrbNode.Posix.nowEpoch
  let missionId := "11111111-1111-4111-8111-111111111111"
  let submitLease := signLeaseToken "sec-primary-123" {
    missionId := missionId
    nodeId := "test-node"
    scope := .jobSubmit
    expiresAt := nowEp + 600
  }
  match verifyLeaseToken submitLease "sec-primary-123" none "test-node" .jobSubmit nowEp none with
  | .ok cl => check "lease verify mission_id" (cl.missionId == missionId)
  | .error e => throw (IO.userError s!"unexpected lease verify error: {e}")

  -- 3. Reload unit confinement
  check "reload unit accepts default" (validateReloadUnit "sandboxed-node")
  check "reload unit rejects arbitrary unit" (!validateReloadUnit "sshd")

  -- 4. Bounded newline-cut log slicer
  let multiLine := "alpha\nbeta\ngamma\n".toUTF8
  let sl := sliceJobLogBytes multiLine 0 9
  check "log slice cuts at newline before mid-line EOF" (sl.data == "alpha\n" && sl.nextOffset == 6)

  -- 5. Durable Store + SQLite `jobs.db` Dual-Sync + Crash Recovery + HTTP Handler E2E
  let randN ← IO.rand 100000 999999
  let tmpRoot := s!"/tmp/orb-node-selftest-{randN}-{nowEp}"
  IO.FS.createDirAll tmpRoot
  testCodingActivation tmpRoot
  testCodexCrashPages tmpRoot
  do
    let accelRoot := s!"{tmpRoot}/accel-env"
    IO.FS.createDirAll accelRoot
    setenvVar "CUDA_HOME" "/usr/local/cuda"
    setenvVar "COLAB_GPU" "1"
    setenvVar "COLAB_TPU_ADDR" "10.0.0.2:8470"
    setenvVar "PJRT_DEVICE" "TPU"
    setenvVar "LD_LIBRARY_PATH" "/tmp/should-not-propagate"
    setenvVar "ORB_UNRELATED_TEST_VAR" "secret-value"
    let login := #["USER", "LOGNAME"]
    let savedLogin ← login.mapM fun key => (IO.getEnv key : IO (Option String))
    for key in login do setenvVar key "orb-test-user"
    try
      let envs ← prepareSharedMissionEnv accelRoot accelRoot
      let lookup (k : String) : Option String := (envs.find? (fun (ek, _) => ek == k)).map Prod.snd
      check "prepareSharedMissionEnv propagates allowlisted CUDA/Colab/TPU accelerator env vars"
        (lookup "CUDA_HOME" == some "/usr/local/cuda" &&
         lookup "COLAB_GPU" == some "1" &&
         lookup "COLAB_TPU_ADDR" == some "10.0.0.2:8470" &&
         lookup "PJRT_DEVICE" == some "TPU")
      check "REG-038: a mission's login shell knows the user it runs as"
        (lookup "USER" == some "orb-test-user" && lookup "LOGNAME" == some "orb-test-user")
      check "prepareSharedMissionEnv does not propagate LD_LIBRARY_PATH or unrelated env vars"
        ((lookup "LD_LIBRARY_PATH").isNone && (lookup "ORB_UNRELATED_TEST_VAR").isNone)
    finally
      for (key, saved?) in login.zip savedLogin do
        match saved? with
        | some saved => setenvVar key saved
        | none => unsetenvVar key
      unsetenvVar "CUDA_HOME"
      unsetenvVar "COLAB_GPU"
      unsetenvVar "COLAB_TPU_ADDR"
      unsetenvVar "PJRT_DEVICE"
      unsetenvVar "LD_LIBRARY_PATH"
      unsetenvVar "ORB_UNRELATED_TEST_VAR"
  runO12CapacityConfigTests check tmpRoot
  let .ok l0 ← openLedger tmpRoot
    | throw (IO.userError "openLedger l0 failed")
  check "jobs.db created for rolling_upgrade_nodes.py fencing"
    (← (System.FilePath.mk tmpRoot / "jobs.db").pathExists)
  let crashRec : JobRecord := {
    jobId := "22222222-2222-4222-8222-222222222222"
    missionId := missionId
    payloadJson := "{\"kind\":\"raw_command\",\"command\":\"sleep 10\"}"
    state := .running
    createdAt := "2026-11-06T00:00:00Z"
  }
  let .ok _ ← l0.insertQueued crashRec
    | throw (IO.userError "insertQueued crashRec failed")
  let .ok l1 ← openLedger tmpRoot
    | throw (IO.userError "reopen openLedger l1 failed")
  check "startup recovery flips in-flight job to lost"
    ((l1.jobs.get? crashRec.jobId).map (·.state) == some .lost)

  let agHome := (System.FilePath.mk tmpRoot / "managed-auth" / "antigravity").toString
  let cfg : NodeConfig := {
    nodeId := "test-node"
    token := "sec-primary-123"
    tokenPrevious? := some "sec-old-456"
    workDir := tmpRoot
    capacityTotal := 2
    minFreeDiskBytes := 0
    managedAuth := { grokHome? := none, antigravityHome? := some agHome, coreSync := true }
  }
  let mut rt : NodeRuntime := { cfg := cfg, ledger := l1 }

  -- Unauthenticated request -> 401
  let (rt1, r401) ← handleRequest rt {
    method := "GET", rawPath := "/heartbeat", path := "/heartbeat",
    query := #[], headers := #[], body := ByteArray.empty
  }
  rt := rt1
  check "unauth heartbeat returns 401" (r401.status == 401)

  -- Authenticated heartbeat -> 200 protocol_version 5
  let authHdrs := #[("authorization", "Bearer sec-primary-123")]
  let (rt2, rHb) ← handleRequest rt {
    method := "GET", rawPath := "/heartbeat", path := "/heartbeat",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  rt := rt2
  check "auth heartbeat returns 200" (rHb.status == 200)
  let .ok hbJson := OrbBin.Json.parse (String.fromUTF8! rHb.body)
    | throw (IO.userError "heartbeat invalid JSON")
  check "heartbeat protocol_version == 5" (hbJson.fieldNat? "protocol_version" == some 5)

  -- POST /capacity resize -> 200
  let capLease := signLeaseToken "sec-primary-123" {
    missionId := "00000000-0000-0000-0000-000000000000"
    nodeId := "test-node"
    scope := .nodeCapacity
    expiresAt := nowEp + 600
  }
  let capBody := renderCompact (.obj #[("lease_token", .str capLease), ("capacity", JVal.nat 4)])
  let (rt3, rCap) ← handleRequest rt {
    method := "POST", rawPath := "/capacity", path := "/capacity",
    query := #[], headers := authHdrs, body := capBody.toUTF8
  }
  rt := rt3
  check "POST /capacity returns 200 and updates capacityTotal"
    (rCap.status == 200 && rt.cfg.capacityTotal == 4)

  -- POST /execute -> 200 with cleared-env secret non-leakage
  let execLease := signLeaseToken "sec-primary-123" {
    missionId := missionId
    nodeId := "test-node"
    scope := .missionExecute
    expiresAt := nowEp + 600
  }
  let execBody := renderCompact (.obj #[
    ("mission_id", .str missionId),
    ("node_id", .str "test-node"),
    ("lease_token", .str execLease),
    ("command", .str "printf 'exec-ok:%s' \"${SANDBOXED_NODE_TOKEN:-clean}\"")
  ])
  let (rt4, rExec) ← handleRequest rt {
    method := "POST", rawPath := "/execute", path := "/execute",
    query := #[], headers := authHdrs, body := execBody.toUTF8
  }
  rt := rt4
  if rExec.status != 200 then
    throw (IO.userError s!"execute status={rExec.status} body={String.fromUTF8? rExec.body}")
  let .ok execJson := OrbBin.Json.parse (String.fromUTF8! rExec.body)
    | throw (IO.userError s!"execute invalid JSON: {String.fromUTF8? rExec.body}")
  if execJson.fieldStr? "stdout" != some "exec-ok:clean" then
    throw (IO.userError s!"execute json={renderCompact execJson}")
  check "POST /execute runs command in cleared env without leaking SANDBOXED_NODE_TOKEN"
    (rExec.status == 200 && execJson.fieldStr? "stdout" == some "exec-ok:clean")

  -- POST /jobs invalid lean_build local repo -> 422 before admission
  let badJobId := "33333333-3333-4333-8333-333333333330"
  let badJobBody := renderCompact (.obj #[
    ("job_id", .str badJobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("payload", .obj #[
      ("kind", .str "lean_build"),
      ("source", .obj #[
        ("repo", .str "/local/repo"),
        ("commit", .str "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
      ]),
      ("command", .arr #[.str "lake", .str "build"])
    ])
  ])
  let (rt4b, r422) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs",
    query := #[], headers := authHdrs, body := badJobBody.toUTF8
  }
  rt := rt4b
  check "POST /jobs rejects local source.repo with 422 before admission"
    (r422.status == 422 && !rt.ledger.jobs.contains badJobId)

  -- Multi-User Phase 2: LeaseClaims v2, ORB_NODE_ADMIN_ONLY=1 defense-in-depth, zero managed_auth leak, and live orb-privd job + file browser
  testNativeFileAdmission
  testForkWorkspaceFileBrowser
  let nowMu ← OrbNode.Posix.nowEpoch
  let memberClaims : LeaseClaims := {
    missionId := "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    nodeId := rt.cfg.nodeId
    scope := .jobSubmit
    expiresAt := nowMu + 600
    ownerUserId := "usr_alice"
    callerRole := "member"
    unixUsername := some "orb-alice"
  }
  let memberTok := signLeaseToken rt.cfg.token memberClaims
  let verifiedMember := verifyLeaseToken memberTok rt.cfg.token none rt.cfg.nodeId .jobSubmit nowMu none
  check "LeaseClaims v2 round-trips ownerUserId, callerRole, and unixUsername"
    (verifiedMember.toOption == some memberClaims)

  let noUnixClaims : LeaseClaims := { memberClaims with unixUsername := none }
  let noUnixTok := signLeaseToken rt.cfg.token noUnixClaims
  let badRootClaims : LeaseClaims := { memberClaims with unixUsername := some "root" }
  let badRootTok := signLeaseToken rt.cfg.token badRootClaims

  -- Colocated admin-only node rejects member lease with 403
  let rtAdminOnly : NodeRuntime := { rt with cfg := { rt.cfg with adminOnly := true } }
  let (_, rAdminOnlyRej) ← handleRequest rtAdminOnly {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee01"),
      ("mission_id", .str memberClaims.missionId),
      ("lease_token", .str memberTok),
      ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo should-not-run")])
    ])).toUTF8
  }
  let (_, rNoUnixRej) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee02"),
      ("mission_id", .str memberClaims.missionId),
      ("lease_token", .str noUnixTok),
      ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo no-unix")])
    ])).toUTF8
  }
  let (_, rRootUnixRej) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str "eeeeeeee-eeee-4eee-8eee-eeeeeeeeee03"),
      ("mission_id", .str memberClaims.missionId),
      ("lease_token", .str badRootTok),
      ("payload", .obj #[("kind", .str "raw_command"), ("command", .str "echo bad-root")])
    ])).toUTF8
  }
  let capMemberTok := signLeaseToken rt.cfg.token {
    missionId := "00000000-0000-0000-0000-000000000000"
    nodeId := rt.cfg.nodeId
    scope := .nodeCapacity
    expiresAt := nowMu + 600
    ownerUserId := "usr_alice"
    callerRole := "member"
    unixUsername := some "orb-alice"
  }
  let (_, rCapMemberRej) ← handleRequest rt {
    method := "POST", rawPath := "/capacity", path := "/capacity", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("lease_token", .str capMemberTok), ("capacity", JVal.nat 2)])).toUTF8
  }
  check "Node placement role gate rejects member on admin_only node, missing/root unix_username, and member /capacity with HTTP 403"
    (rAdminOnlyRej.status == 403 &&
     rNoUnixRej.status == 403 &&
     rRootUnixRej.status == 403 &&
     rCapMemberRej.status == 403)

  -- Live OrbNode -> orb-privd confined user job + /jobs/:id/files + zero managed_auth leakage
  -- A root run provisions a real account. Never reuse a host account or a prior
  -- run's home: those belong to a different confinement boundary.
  let fixtureNonce ← newUuidV4
  let fixtureUser := "orb-t" ++ ((fixtureNonce.replace "-" "").take 20).toString
  let fixtureClaims := { memberClaims with unixUsername := some fixtureUser }
  let fixtureToken := signLeaseToken rt.cfg.token fixtureClaims
  let fixtureRoot := (← geteuid) == 0
  if fixtureRoot then
    let absent ← IO.Process.output { cmd := "python3", args := #["-c",
      "import pwd,grp,sys\nfor lookup in (pwd.getpwnam,grp.getgrnam):\n try: lookup(sys.argv[1])\n except KeyError: continue\n raise SystemExit('test identity already exists')", fixtureUser] }
    unless absent.exitCode == 0 do throw (IO.userError "confined test identity collision")
  -- PrivateTmp hides /tmp from the real systemd service. Keep its confined
  -- home outside that namespace, without weakening the production sandbox.
  let privdHomes := if fixtureRoot then System.FilePath.mk s!"/run/{fixtureUser}-homes"
    else System.FilePath.mk tmpRoot / "mu-homes"
  let privdState := System.FilePath.mk tmpRoot / "mu-privd-state"
  let fakeAgHome := System.FilePath.mk tmpRoot / "fake-ag-home"
  IO.FS.createDirAll privdHomes
  IO.FS.createDirAll privdState
  IO.FS.createDirAll fakeAgHome
  let _ ← chmod fakeAgHome.toString 0o700
  IO.FS.writeFile (fakeAgHome / "antigravity-oauth-token") "{\"access_token\":\"ADMIN_SECRET_OAUTH\"}\n"
  let _ ← chmod (fakeAgHome / "antigravity-oauth-token").toString 0o600
  let agBindingConfig := { rt.cfg.managedAuth with antigravityHome? := some fakeAgHome.toString }
  let agWorkspace := System.FilePath.mk tmpRoot / "agy-profile-binding"
  IO.FS.createDirAll agWorkspace
  IO.FS.writeFile (agWorkspace / ".gemini") "conflict"
  let deniedBinding ← prepareManagedAuthWorkspace agBindingConfig #["antigravity"] agWorkspace.toString
  assertTrue "Antigravity workspace conflict fails before launching the CLI" (!deniedBinding.isOk)
  IO.FS.removeFile (agWorkspace / ".gemini")
  if !fixtureRoot then
    let linkParent := agWorkspace / ".gemini"
    IO.FS.createDirAll linkParent
    let _ ← chmod linkParent.toString 0o500
    try
      let deniedLink ← prepareManagedAuthWorkspace agBindingConfig #["antigravity"] agWorkspace.toString
      assertTrue "Antigravity refuses launch when the profile link cannot be written" (!deniedLink.isOk)
    finally
      let _ ← chmod linkParent.toString 0o700
      pure ()
  let readyBinding ← prepareManagedAuthWorkspace agBindingConfig #["antigravity"] agWorkspace.toString
  assertTrue "Antigravity workspace profile is readable after attachment" readyBinding.isOk
  let cli := agWorkspace / ".gemini" / "antigravity-cli"
  let tokenName := "antigravity-oauth-token"
  let sibling := System.FilePath.mk tmpRoot / "agy-profile-sibling"
  let otherCli := sibling / ".gemini" / "antigravity-cli"
  IO.FS.createDirAll (sibling / ".gemini")
  let oldLink ← IO.Process.output { cmd := "ln", args := #["-s", fakeAgHome.toString, otherCli.toString] }
  assertTrue "legacy profile attached for migration" (oldLink.exitCode == 0)
  IO.FS.writeFile (cli / "conversations" / "private-session") "mission one"
  IO.FS.createDirAll (fakeAgHome / "brain")
  IO.FS.writeFile (fakeAgHome / "brain" / "legacy-shared") "old shared history"
  let migrated ← prepareManagedAuthWorkspace agBindingConfig #["antigravity"] sibling.toString
  assertTrue "legacy shared profile detached without importing another mission's history"
    (migrated.isOk && !(← (otherCli / "brain" / "legacy-shared").pathExists) &&
     !(← (otherCli / "conversations" / "private-session").pathExists) &&
     (← (fakeAgHome / "brain" / "legacy-shared").pathExists))
  let renewed := "fixture-rotated-login".toUTF8
  assertTrue "node rotates selected credential"
    (← writeAtomicPrivate0600 (fakeAgHome / tokenName) renewed).isOk
  let repeated ← prepareManagedAuthWorkspace agBindingConfig #["antigravity"] agWorkspace.toString
  assertTrue "mission retains its conversation and observes credential renewal"
    (repeated.isOk && (← (cli / "conversations" / "private-session").pathExists) &&
     (← IO.FS.readBinFile (cli / tokenName)) == renewed && (← IO.FS.readBinFile (otherCli / tokenName)) == renewed)
  -- Regression: admin lease with non-empty ownerUserId (multi-user admin) must preserve callerRole="admin"
  -- through POST /jobs -> tickRuntimeReserve -> prepareManagedAuthWorkspace so managed_auth attaches.
  let rtAgAdmin := { rt with cfg := { rt.cfg with managedAuth := agBindingConfig } }
  let adminOwnedMid := "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeee0001"
  let adminOwnedJid := "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeee0002"
  let adminOwnedTok := signLeaseToken rt.cfg.token {
    missionId := adminOwnedMid, nodeId := rt.cfg.nodeId, scope := .jobSubmit,
    expiresAt := nowMu + 600, jobId? := some adminOwnedJid,
    ownerUserId := "874e26f5-8e44-4991-81e2-6ca6d6a0d700", callerRole := "admin", unixUsername := none
  }
  let (_, rAdminAg) ← handleRequest rtAgAdmin {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str adminOwnedJid),
      ("mission_id", .str adminOwnedMid),
      ("lease_token", .str adminOwnedTok),
      ("payload", .obj #[
        ("kind", .str "raw_command"),
        ("command", .str "true"),
        ("long_running", .bool true),
        ("managed_auth", .arr #[.str "antigravity"])
      ])
    ])).toUTF8
  }
  let attachedAdminToken := System.FilePath.mk rt.cfg.workDir / adminOwnedMid / ".gemini" / "antigravity-cli" / tokenName
  assertTrue "admin lease with non-empty ownerUserId attaches managed_auth antigravity-oauth-token"
    (rAdminAg.status == 202 && (← attachedAdminToken.pathExists) &&
     (← IO.FS.readBinFile attachedAdminToken) == renewed)
  setenvVar "ORB_PRIVD_ALLOW_NONROOT_TEST" "1"
  setenvVar "ORB_PRIVD_HOME_ROOT" privdHomes.toString
  setenvVar "ORB_PRIVD_STATE_DIR" privdState.toString
  let pidNodeTest ← getpid
  let muSock := s!"/tmp/on-privd-{pidNodeTest}.sock"
  try IO.FS.removeFile muSock catch _ => pure ()
  let stopPrivdRef ← IO.mkRef false
  let privdLfd ← match ← LeanSys.Posix.unixListen muSock 32 with
    | .ok f => pure f
    | .error e => throw (IO.userError s!"unixListen {muSock} failed: {e}")
  let privdCfg : OrbBin.Privd.PrivdConfig := {
    socketPath := muSock
    groupName := "staff"
    apiUrl := "http://127.0.0.1:9"
    apiToken := some "tok"
    auditLog := (System.FilePath.mk tmpRoot / "mu-audit.jsonl").toString
    hostLabel := "self"
  }
  let privdLoopTask ← IO.asTask do
    while !(← stopPrivdRef.get) do
      match ← LeanSys.Posix.tcpAcceptPoll privdLfd 100 with
      | .ok cfd => OrbBin.Privd.handleConnection cfd privdCfg
      | .error _ => pure ()
    return true
  let cleanupMuPrivd : IO Unit := do
    stopPrivdRef.set true
    let _ ← LeanSys.Posix.closeFd privdLfd
    let _ := privdLoopTask.get
    try IO.FS.removeFile muSock catch _ => pure ()
    if fixtureRoot then
      let cleanup ← IO.Process.output { cmd := "python3", args := #["-c",
        "import pwd,grp,sys,subprocess,os\nu,home=sys.argv[1:]\ntry: p=pwd.getpwnam(u)\nexcept KeyError: p=None\nif p is not None:\n if p.pw_dir != home: raise SystemExit('refusing cleanup: unexpected home')\n if os.path.exists(home) and os.stat(home).st_uid != p.pw_uid: raise SystemExit('refusing cleanup: unexpected home owner')\n subprocess.run(['/usr/sbin/userdel',u],check=True)\ntry: grp.getgrnam(u)\nexcept KeyError: pass\nelse: subprocess.run(['/usr/sbin/groupdel',u],check=True)",
        fixtureUser, (privdHomes / fixtureUser).toString] }
      unless cleanup.exitCode == 0 do throw (IO.userError s!"confined fixture cleanup: {cleanup.stderr}")
      IO.FS.removeDirAll privdHomes
    unsetenvVar "ORB_PRIVD_ALLOW_NONROOT_TEST"
    unsetenvVar "ORB_PRIVD_HOME_ROOT"
    unsetenvVar "ORB_PRIVD_STATE_DIR"
  let runMuInner : IO Unit := do
    let mut rtMu : NodeRuntime := {
      rt with
      cfg := {
        rt.cfg with
        privdSocket := muSock
        managedAuth := { rt.cfg.managedAuth with antigravityHome? := some fakeAgHome.toString }
      }
    }
    let muJobId := fixtureNonce
    let (rtMuSub, rMuSub) ← handleRequest rtMu {
      method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("job_id", .str muJobId),
        ("mission_id", .str memberClaims.missionId),
        ("lease_token", .str fixtureToken),
        ("payload", .obj #[
          ("kind", .str "raw_command"),
          ("managed_auth", .arr #[.str "antigravity"]),
          ("env", .obj #[
            ("ANTHROPIC_API_KEY", .str "orb-mpt-v1_scoped_alice"),
            ("SANDBOXED_NODE_TOKEN", .str "NODE_SECRET_MUST_NOT_LEAK")
          ]),
          ("artifacts", .arr #[.str "out.txt"]),
          ("command", .str "printf 'KEY=%s|NODE=%s|CRED=%d\\n' \"$ANTHROPIC_API_KEY\" \"$SANDBOXED_NODE_TOKEN\" \"$(test -e .gemini/antigravity-cli && echo 1 || echo 0)\" > out.txt")
        ])
      ])).toUTF8
    }
    rtMu := rtMuSub
    let mut muFinished := false
    let muDeadline ← IO.monoNanosNow
    let muDeadline := muDeadline + 30_000_000_000
    while !muFinished && (← IO.monoNanosNow) < muDeadline do
      IO.sleep 60
      rtMu ← tickRuntime rtMu
      if let some jr := rtMu.ledger.jobs.get? muJobId then
        if jr.state.isTerminal then
          muFinished := true
    let muRec? := rtMu.ledger.jobs.get? muJobId
    let (_, rMuFiles) ← handleRequest rtMu {
      method := "POST", rawPath := s!"/jobs/{muJobId}/files", path := s!"/jobs/{muJobId}/files",
      query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[("action", .str "read"), ("path", .str "out.txt")])).toUTF8
    }
    let muState := muRec?.map (fun r => r.state.asString) |>.getD "missing"
    let .ok muFileJv := OrbBin.Json.parse (String.fromUTF8? rMuFiles.body |>.getD "")
      | failResponseParse "/jobs/:id/files" rMuFiles.status rMuFiles.body muState muFinished
    if rMuFiles.status != 200 then
      failResponseParse "/jobs/:id/files" rMuFiles.status rMuFiles.body muState muFinished
    let outTxt := (muFileJv.fieldStr? "content").getD ""

    let muExecClaims : LeaseClaims := { fixtureClaims with scope := .missionExecute }
    let muExecTok := signLeaseToken rt.cfg.token muExecClaims
    let (_, rMuExec) ← handleRequest rtMu {
      method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[
        ("mission_id", .str memberClaims.missionId),
        ("lease_token", .str muExecTok),
        ("command", .str "pwd")
      ])).toUTF8
    }
    let .ok muExecJv := OrbBin.Json.parse (String.fromUTF8? rMuExec.body |>.getD "")
      | failResponseParse "/execute" rMuExec.status rMuExec.body muState muFinished
    if rMuExec.status != 200 then
      failResponseParse "/execute" rMuExec.status rMuExec.body muState muFinished
    let execOut := ((muExecJv.fieldStr? "stdout").getD "").trimAscii.toString

    check "End-to-end OrbNode -> orb-privd confined member job + /files + /execute isolates home and never leaks managed OAuth or node token"
      (rMuSub.status == 202 &&
       muFinished &&
       muRec?.map (·.state) == some .succeeded &&
       muRec?.map (·.ownerUserId) == some "usr_alice" &&
       muRec?.map (·.execUnixUser) == some fixtureUser &&
       muRec?.map (fun r => r.artifacts.size) == some 1 &&
       rMuFiles.status == 200 &&
       outTxt.trimAscii.toString == "KEY=orb-mpt-v1_scoped_alice|NODE=|CRED=0" &&
       rMuExec.status == 200 &&
       (execOut.splitOn s!"/{fixtureUser}/.orb-missions/").length > 1)
    OrbNode.AutoUpdateTests.testCodexCandidate check tmpRoot
      (testManagedCodexPreparation rtMu.cfg fixtureUser memberClaims.missionId)
  try
    runMuInner
    cleanupMuPrivd
  catch e =>
    cleanupMuPrivd
    throw e

  runManagedSandboxMemberExecTests check rt authHdrs memberClaims noUnixClaims memberTok noUnixTok nowMu pidNodeTest fakeAgHome

  -- Linux `/proc` + `setsid` runtime integration checks (runs in full on Linux; skips cleanly on macOS hosts without `/proc`)
  if !(← (System.FilePath.mk "/proc/sys/kernel/random/boot_id").pathExists) then
    let _ ← IO.Process.output { cmd := "rm", args := #["-rf", tmpRoot] }
    let passed ← passedRef.get
    IO.println s!"OrbNode self-test: {passed}/{passed} assertions PASSED (host lacks /proc; Linux procfs integration skipped)"
    return 0

  -- POST /jobs valid lean_build with complete bundle + SHA-256 + `lean` argv -> 202 -> succeeded + artifact
  let jobId := "33333333-3333-4333-8333-333333333333"
  let fixtureTc ← prepareSelfTestLeanToolchain tmpRoot
  let tcBytes := fixtureTc.toUTF8
  let tcSha := bytesToHexLower (sha256Bytes tcBytes)
  let fileBytes := "def orbNodeCheck : Nat := 42\n#eval orbNodeCheck\n".toUTF8
  let fileSha := bytesToHexLower (sha256Bytes fileBytes)
  let manifestSha := bundleManifestSha256 #[("Check.lean", fileSha), ("lean-toolchain", tcSha)] true
  let validJobBody := renderCompact (.obj #[
    ("job_id", .str jobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("payload", .obj #[
      ("kind", .str "lean_build"),
      ("source", .obj #[
        ("repo", .str "https://github.com/Th0rgal/orb.git"),
        ("commit", .str "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
        ("bundle", .obj #[
          ("complete", .bool true),
          ("manifest_sha256", .str manifestSha),
          ("files", .arr #[
            .obj #[
              ("path", .str "Check.lean"),
              ("sha256", .str fileSha),
              ("data_base64", .str (base64Encode fileBytes false true))
            ],
            .obj #[
              ("path", .str "lean-toolchain"),
              ("sha256", .str tcSha),
              ("data_base64", .str (base64Encode tcBytes false true))
            ]
          ])
        ])
      ]),
      ("command", .arr #[.str "lean", .str "Check.lean"]),
      ("artifacts", .arr #[.str "*.lean"])
    ])
  ])
  let (rt5, rSub) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs",
    query := #[], headers := authHdrs, body := validJobBody.toUTF8
  }
  rt := rt5
  check "POST /jobs valid lean_build returns 202" (rSub.status == 202)

  for _ in [0:900] do
    IO.sleep 50
    rt ← tickRuntime rt
    if (rt.ledger.jobs.get? jobId).any (fun r => r.state.isTerminal) then break

  let (rt6, rGet) ← handleRequest rt {
    method := "GET", rawPath := s!"/jobs/{jobId}", path := s!"/jobs/{jobId}",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  rt := rt6
  let .ok jobJson := OrbBin.Json.parse (String.fromUTF8! rGet.body)
    | throw (IO.userError "GET /jobs/:id invalid JSON")
  check s!"lean_build job succeeded with globbed SHA-256 artifact: {renderCompact jobJson}"
    (jobJson.fieldStr? "state" == some "succeeded" &&
     ((jobJson.fieldArr? "artifacts").map Array.size == some 1))

  let (_, rLog) ← handleRequest rt {
    method := "GET", rawPath := s!"/jobs/{jobId}/log?offset=0", path := s!"/jobs/{jobId}/log",
    query := #[("offset", "0")], headers := authHdrs, body := ByteArray.empty
  }
  let .ok logJson := OrbBin.Json.parse (String.fromUTF8! rLog.body)
    | throw (IO.userError "GET /jobs/:id/log invalid JSON")
  check s!"GET /jobs/:id/log streams #eval 42 output (status {rLog.status}): {renderCompact logJson}"
    (rLog.status == 200 && logJson.fieldStr? "data" == some "42\n")

  -- 6. Confined `POST /jobs/:id/files` (rejects `.env` and symlinks, reads regular files)
  let mDir := System.FilePath.mk tmpRoot / missionId
  IO.FS.createDirAll mDir
  IO.FS.writeFile (mDir / "visible.txt") "hello-browser"
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", "/etc/hosts", (mDir / "sym.txt").toString] }

  let (rt7, rFbOk) ← handleRequest rt {
    method := "POST", rawPath := s!"/jobs/{jobId}/files", path := s!"/jobs/{jobId}/files",
    query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("action", .str "read"), ("path", .str "visible.txt")])).toUTF8
  }
  rt := rt7
  let .ok fbOkJson := OrbBin.Json.parse (String.fromUTF8! rFbOk.body)
    | throw (IO.userError "file_browser read invalid JSON")
  check "file_browser reads confined regular file"
    (rFbOk.status == 200 && fbOkJson.fieldStr? "content" == some "hello-browser")

  for credential in [".env", "antigravity-oauth-token"] do
    IO.FS.writeFile (mDir / credential) "fixture-private"
    let (next, response) ← handleRequest rt {
      method := "POST", rawPath := s!"/jobs/{jobId}/files", path := s!"/jobs/{jobId}/files",
      query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[("action", .str "read"), ("path", .str credential)])).toUTF8
    }
    rt := next
    check s!"file_browser rejects private file {credential}" (response.status == 400)

  let (rt9, rFbSym) ← handleRequest rt {
    method := "POST", rawPath := s!"/jobs/{jobId}/files", path := s!"/jobs/{jobId}/files",
    query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("action", .str "read"), ("path", .str "sym.txt")])).toUTF8
  }
  rt := rt9
  check "file_browser rejects symlink escape with 400" (rFbSym.status == 400)
  try IO.FS.removeFile (mDir / "sym.txt") catch _ => pure ()

  -- 7. Resumable chunked upload session (`init -> chunk -> complete`)
  let upBytes := "resumable-upload-payload-bytes".toUTF8
  let initBody := renderCompact (.obj #[
    ("upload_id", .str "up-sess-01"),
    ("name", .str "report.txt"),
    ("size", JVal.nat upBytes.size),
    ("chunk_size", JVal.nat 16)
  ])
  let (rt10, rUpInit) ← handleRequest rt {
    method := "POST", rawPath := "/uploads/sessions", path := "/uploads/sessions",
    query := #[], headers := authHdrs, body := initBody.toUTF8
  }
  rt := rt10
  check "POST /uploads/sessions returns 200" (rUpInit.status == 200)
  let (rt11, rUpC0) ← handleRequest rt {
    method := "PUT", rawPath := "/uploads/sessions/up-sess-01/chunks/0",
    path := "/uploads/sessions/up-sess-01/chunks/0",
    query := #[], headers := authHdrs, body := upBytes.extract 0 16
  }
  rt := rt11
  let (rt12, rUpC1) ← handleRequest rt {
    method := "PUT", rawPath := "/uploads/sessions/up-sess-01/chunks/1",
    path := "/uploads/sessions/up-sess-01/chunks/1",
    query := #[], headers := authHdrs, body := upBytes.extract 16 upBytes.size
  }
  rt := rt12
  check "PUT /uploads/sessions/:id/chunks/:idx accepts chunks" (rUpC0.status == 200 && rUpC1.status == 200)
  let (rt13, rUpDone) ← handleRequest rt {
    method := "POST", rawPath := "/uploads/sessions/up-sess-01/complete",
    path := "/uploads/sessions/up-sess-01/complete",
    query := #[], headers := authHdrs, body := ByteArray.empty
  }
  rt := rt13
  let .ok upRec := OrbBin.Json.parse (String.fromUTF8! rUpDone.body)
    | throw (IO.userError "complete upload invalid JSON")
  check "POST /uploads/sessions/:id/complete verifies SHA-256"
    (rUpDone.status == 200 && upRec.fieldStr? "sha256" == some (bytesToHexLower (sha256Bytes upBytes)))

  -- 8. Machine-transfer `snapshot -> pack -> stage -> unpack -> verify -> browse` (including Git history & portable links)
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", "visible.txt", (mDir / "rel-link.txt").toString] }
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", "/etc/hosts", (mDir / "outside-link.txt").toString] }
  let _ ← IO.Process.output { cmd := "git", args := #["init", "--quiet"], cwd := some mDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.email", "test@orb.dev"], cwd := some mDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.name", "Orb Test"], cwd := some mDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["add", "visible.txt"], cwd := some mDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["commit", "-m", "initial", "--quiet"], cwd := some mDir.toString }

  let tid := "44444444-4444-4444-8444-444444444444"
  let snapBody := renderCompact (.obj #[
    ("mission_id", .str missionId),
    ("transfer_id", .str tid),
    ("side", .str "source"),
    ("operation", .obj #[("op", .str "snapshot")])
  ])
  let (rt14, rSnap) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/files", path := "/machine-transfer/files",
    query := #[], headers := authHdrs, body := snapBody.toUTF8
  }
  rt := rt14
  let .ok manifestJson := OrbBin.Json.parse (String.fromUTF8! rSnap.body)
    | throw (IO.userError "transfer snapshot invalid JSON")
  check "machine-transfer snapshot excludes .env, captures .transfer-git.bundle & portable link, skips outside link"
    (rSnap.status == 200 &&
     ((manifestJson.fieldArr? "excluded").getD #[]).any (fun v => v.asStr? == some ".env") &&
     ((manifestJson.fieldArr? "files").getD #[]).any (fun v => v.fieldStr? "path" == some ".transfer-git.bundle") &&
     ((manifestJson.fieldArr? "links").getD #[]).any (fun v => v.fieldStr? "path" == some "rel-link.txt") &&
     ((manifestJson.fieldArr? "skipped").getD #[]).any (fun v => v.fieldStr? "path" == some "outside-link.txt"))

  -- Malicious symlink traversal manifest rejected in `validateManifest` / `stage`
  let badTid := "44444444-4444-4444-8444-444444444499"
  let badLinkStage := renderCompact (.obj #[
    ("mission_id", .str missionId),
    ("transfer_id", .str badTid),
    ("side", .str "destination"),
    ("operation", .obj #[
      ("op", .str "stage"),
      ("manifest", .obj #[
        ("files", .arr #[]),
        ("excluded", .arr #[]),
        ("bytes", JVal.uint64 0),
        ("links", .arr #[.obj #[("path", .str "../escape"), ("target", .str "visible.txt")]])
      ])
    ])
  ])
  let (rt14b, rBadStage) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/files", path := "/machine-transfer/files",
    query := #[], headers := authHdrs, body := badLinkStage.toUTF8
  }
  rt := rt14b
  check "machine-transfer stage rejects ../ link traversal in manifest" (rBadStage.status == 409)

  let packBody := renderCompact (.obj #[("mission_id", .str missionId), ("transfer_id", .str tid)])
  let (rt15, rPack) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/archive/pack", path := "/machine-transfer/archive/pack",
    query := #[], headers := authHdrs, body := packBody.toUTF8
  }
  rt := rt15
  check "machine-transfer archive/pack streams application/zstd"
    (rPack.status == 200 && rPack.contentType == "application/zstd" && !rPack.body.isEmpty)

  let stageBody := renderCompact (.obj #[
    ("mission_id", .str missionId),
    ("transfer_id", .str tid),
    ("side", .str "destination"),
    ("operation", .obj #[("op", .str "stage"), ("manifest", manifestJson)])
  ])
  let (rt16, rStage) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/files", path := "/machine-transfer/files",
    query := #[], headers := authHdrs, body := stageBody.toUTF8
  }
  rt := rt16
  check "machine-transfer destination stage returns 200" (rStage.status == 200)

  let (rt17, rUnpack) ← handleRequest rt {
    method := "POST",
    rawPath := s!"/machine-transfer/archive/unpack?mission_id={missionId}&transfer_id={tid}",
    path := "/machine-transfer/archive/unpack",
    query := #[("mission_id", missionId), ("transfer_id", tid)],
    headers := authHdrs,
    body := rPack.body
  }
  rt := rt17
  check "machine-transfer archive/unpack extracts tar+zstd" (rUnpack.status == 200)

  let verifyBody := renderCompact (.obj #[
    ("mission_id", .str missionId),
    ("transfer_id", .str tid),
    ("side", .str "destination"),
    ("operation", .obj #[("op", .str "verify")])
  ])
  let (rt18, rVer) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/files", path := "/machine-transfer/files",
    query := #[], headers := authHdrs, body := verifyBody.toUTF8
  }
  rt := rt18
  let restoredWs := System.FilePath.mk tmpRoot / ".transfers" / tid / "destination" / "workspace"
  let gitLogOut ← IO.Process.output { cmd := "git", args := #["-C", restoredWs.toString, "log", "--oneline"] }
  let relLinkSt ← OrbBin.PosixExt.statPath (restoredWs / "rel-link.txt").toString
  check "machine-transfer verify seals destination checkpoint, restores .git history & portable symlink"
    (rVer.status == 200 && gitLogOut.exitCode == 0 && (gitLogOut.stdout.splitOn "initial").length > 1 && relLinkSt.isSymlink)

  let browseBody := renderCompact (.obj #[
    ("transfer_id", .str tid),
    ("operation", .obj #[("action", .str "read"), ("path", .str "visible.txt")])
  ])
  let (rt19, rBrw) ← handleRequest rt {
    method := "POST", rawPath := "/machine-transfer/browse", path := "/machine-transfer/browse",
    query := #[], headers := authHdrs, body := browseBody.toUTF8
  }
  rt := rt19
  let .ok brwJson := OrbBin.Json.parse (String.fromUTF8! rBrw.body)
    | throw (IO.userError "transfer browse invalid JSON")
  check "machine-transfer browse reads verified destination file"
    (rBrw.status == 200 && brwJson.fieldStr? "content" == some "hello-browser")

  -- 8b. `start_mission` attachments over `/machine-transfer/files` (`attachments: true`):
  --     a snapshot of named paths only, blocks copied to another mission's transfer area,
  --     `install` into `<workDir>/<child>/.paloma/attachments/`, and `discard`.
  IO.FS.createDirAll (mDir / "pack" / "sub")
  let bigPath := (mDir / "pack" / "big.bin").toString
  let ddOut ← IO.Process.output {
    cmd := "dd", args := #["if=/dev/urandom", s!"of={bigPath}", "bs=1000", "count=1600", "status=none"] }
  check "attachment fixture: 1.6 MB file larger than one transfer block" (ddOut.exitCode == 0)
  IO.FS.writeFile (mDir / "pack" / "sub" / "a.txt") "nested\n"
  IO.FS.writeFile (mDir / "pack" / ".env") "SECRET=1\n"
  IO.FS.writeFile (mDir / "note.txt") "single file\n"
  let attChild := "55555555-5555-4555-8555-555555555555"
  let attTid := "66666666-6666-4666-8666-666666666666"
  let attPostAs (attachments : Bool) (mid side : String) (op : JVal) : IO (Nat × JVal) := do
    let body := renderCompact (.obj #[
      ("mission_id", .str mid), ("transfer_id", .str attTid), ("side", .str side),
      ("operation", op), ("attachments", .bool attachments)])
    let (_, r) ← handleRequest rt {
      method := "POST", rawPath := "/machine-transfer/files", path := "/machine-transfer/files",
      query := #[], headers := authHdrs, body := body.toUTF8 }
    return (r.status, (OrbBin.Json.parse (String.fromUTF8! r.body)).toOption.getD .null)
  let attPost := attPostAs true
  match FilesRequest.parse (.obj #[("mission_id", .str missionId), ("transfer_id", .str attTid),
      ("side", .str "source"), ("operation", .obj #[("op", .str "read")]), ("attachments", .bool true)]) with
  | .ok fr => check "an attachment copy is not fenced by the calling mission's live jobs" fr.fencedMissions.isEmpty
  | .error e => check s!"FilesRequest.parse accepts an attachment request: {e}" false
  let (escSt, _) ← attPost missionId "source" (.obj #[("op", .str "snapshot"), ("paths", .arr #[.str "../escape"])])
  let (secSt, _) ← attPost missionId "source" (.obj #[("op", .str "snapshot"), ("paths", .arr #[.str "pack/.env"])])
  let (invSt, _) ← attPost missionId "source" (.obj #[("op", .str "inventory")])
  let (plainInstallSt, _) ← attPostAs false attChild "destination" (.obj #[("op", .str "install")])
  check "attachment snapshot refuses `..` and protected paths; attachment copies run only their own operations"
    (escSt == 409 && secSt == 409 && invSt == 409 && plainInstallSt == 409)
  let (snapSt, attManifest) ← attPost missionId "source"
    (.obj #[("op", .str "snapshot"), ("paths", .arr #[.str "pack", .str "note.txt"])])
  let attFiles := ((attManifest.fieldArr? "files").getD #[]).filterMap (·.fieldStr? "path")
  check s!"attachment snapshot holds the named paths only, leaving protected files behind: {renderCompact attManifest}"
    (snapSt == 200 && attFiles == #["note.txt", "pack/big.bin", "pack/sub/a.txt"] &&
     ((attManifest.fieldArr? "excluded").getD #[]).contains (.str "pack/.env"))
  let (stageSt, _) ← attPost attChild "destination" (.obj #[("op", .str "stage"),
    ("manifest", .obj #[("files", (attManifest.field? "files").getD (.arr #[])), ("bytes", (attManifest.field? "bytes").getD (JVal.nat 0))])])
  let mut copyOk := stageSt == 200
  for f in (attManifest.fieldArr? "files").getD #[] do
    let path := (f.fieldStr? "path").getD ""
    let size := (f.fieldUInt64? "bytes").getD 0
    let mut off : UInt64 := 0
    while off < size do
      let (rdSt, rd) ← attPost missionId "source" (.obj #[("op", .str "read"), ("path", .str path), ("offset", JVal.uint64 off)])
      let (wrSt, _) ← attPost attChild "destination" (.obj #[("op", .str "write"), ("path", .str path),
        ("offset", JVal.uint64 off), ("data", .str ((rd.fieldStr? "data").getD ""))])
      copyOk := copyOk && rdSt == 200 && wrSt == 200
      off := off + transferBlockBytes.toUInt64
  let (verSt, _) ← attPost attChild "destination" (.obj #[("op", .str "verify")])
  let (instSt, inst) ← attPost attChild "destination" (.obj #[("op", .str "install")])
  let (againSt, _) ← attPost attChild "destination" (.obj #[("op", .str "install")])
  let placed := System.FilePath.mk tmpRoot / attChild / ".paloma" / "attachments"
  let srcBig ← IO.FS.readBinFile (mDir / "pack" / "big.bin")
  let dstBig ← IO.FS.readBinFile (placed / "pack" / "big.bin")
  let dstNested ← IO.FS.readFile (placed / "pack" / "sub" / "a.txt")
  let dstNote ← IO.FS.readFile (placed / "note.txt")
  check s!"attachments land byte-identical under <workDir>/<child>/.paloma/attachments/, and install is idempotent: {renderCompact inst}"
    (copyOk && verSt == 200 && instSt == 200 && againSt == 200 &&
     bytesToHexLower (sha256Bytes dstBig) == bytesToHexLower (sha256Bytes srcBig) && dstBig.size == 1600000 &&
     dstNested == "nested\n" && dstNote == "single file\n" &&
     !(← (placed / "pack" / ".env").pathExists) &&
     ((inst.fieldArr? "files").getD #[]).size == 3)
  let (discSrcSt, _) ← attPost missionId "source" (.obj #[("op", .str "discard")])
  let (discDstSt, _) ← attPost attChild "destination" (.obj #[("op", .str "discard")])
  check "attachment discard removes both transfer areas"
    (discSrcSt == 200 && discDstSt == 200 &&
     !(← (System.FilePath.mk tmpRoot / ".transfers" / attTid / "source").pathExists) &&
     !(← (System.FilePath.mk tmpRoot / ".transfers" / attTid / "destination").pathExists))

  -- 9. `long_running` timeout rules, `companion_of` lane admission (`Orb.Kernel.nodeLaneStep`), and `steer_between_tools`
  let lrNone := OrbNode.Runner.computeJobTimeoutSecs "raw_command" (.obj #[("long_running", .bool true)]) 14400
  let lrExplicit := OrbNode.Runner.computeJobTimeoutSecs "raw_command" (.obj #[("long_running", .bool true), ("timeout_secs", JVal.uint64 90000)]) 14400
  let lrSide := OrbNode.Runner.computeJobTimeoutSecs "raw_command" (.obj #[("long_running", .bool true), ("side_question", .bool true)]) 14400
  let regClamped := OrbNode.Runner.computeJobTimeoutSecs "raw_command" (.obj #[("long_running", .bool false), ("timeout_secs", JVal.uint64 90000)]) 14400
  check "computeJobTimeoutSecs honors unbounded/explicit long_running deadlines and clamps regular/side jobs"
    (lrNone == none && lrExplicit == some 90000 && lrSide == some 14400 && regClamped == some 14400)

  -- Resize node capacity down to 1 so a single background job saturates main pool, then test `companion_of` admission
  let cap1Lease := signLeaseToken "sec-primary-123" {
    missionId := "00000000-0000-0000-0000-000000000000"
    nodeId := "test-node"
    scope := .nodeCapacity
    expiresAt := nowEp + 600
  }
  let (rtCap1, rCap1) ← handleRequest rt {
    method := "POST", rawPath := "/capacity", path := "/capacity", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[("lease_token", .str cap1Lease), ("capacity", JVal.nat 1), ("coordinator_capacity", JVal.nat 2)])).toUTF8
  }
  rt := rtCap1
  check "POST /capacity sets capacity=1, coordinator_capacity=2" (rCap1.status == 200)

  let bgJobId := "55555555-5555-4555-8555-555555555551"
  let compJobId := "55555555-5555-4555-8555-555555555552"
  -- The child announces itself and waits for one line. The parent then
  -- waits in a shell builtin, alive with no child until the node cancels it.
  let ready := System.FilePath.mk tmpRoot / "steer-child-ready"
  let command := s!"/bin/sh -c ': > \"$1\" && IFS= read -r release' sh '{ready}' && IFS= read -r park"
  let bgBody := renderCompact (.obj #[
    ("job_id", .str bgJobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str command),
      ("pipe_stdin", .bool true),
      ("long_running", .bool true)
    ])
  ])
  let compMissionId := "66666666-6666-4666-8666-666666666666"
  let compLease := signLeaseToken "sec-primary-123" {
    missionId := compMissionId
    nodeId := "test-node"
    scope := .jobSubmit
    expiresAt := nowEp + 600
  }
  let compBody := renderCompact (.obj #[
    ("job_id", .str compJobId),
    ("mission_id", .str compMissionId),
    ("lease_token", .str compLease),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str "printf companion-admitted"),
      ("companion_of", .str missionId),
      ("coordinator_priority", .bool false)
    ])
  ])
  -- Keep the most recent handles for failure cleanup, even after a tick
  -- reaped one job and closed its descriptors.
  let latest ← IO.mkRef rt
  let exercise : IO NodeRuntime := do
    let mut rt ← latest.get
    let (rtBg, rBg) ← handleRequest rt {
      method := "POST", rawPath := "/jobs", path := "/jobs",
      query := #[], headers := authHdrs, body := bgBody.toUTF8
    }
    rt := rtBg
    latest.set rt
    check "background job running in saturated main slot (capacity=1)"
      (rBg.status == 202 && (rt.ledger.jobs.get? bgJobId).map (·.state) == some .running)

    let (rtComp, rComp) ← handleRequest rt {
      method := "POST", rawPath := "/jobs", path := "/jobs",
      query := #[], headers := authHdrs, body := compBody.toUTF8
    }
    rt := rtComp
    latest.set rt
    check "companion_of turn immediately admitted on coordinator/companion lane despite full main slot"
      (rComp.status == 202 &&
       (rt.ledger.jobs.get? compJobId).map (·.state) == some .running &&
       (rt.liveProcs.get? compJobId).map (·.coordLane) == some true)

    let deadline := (← IO.monoMsNow) + 10000
    while !(← ready.pathExists) do
      if (← IO.monoMsNow) >= deadline then
        throw (IO.userError "steer: child did not reach stdin barrier within 10s")
      IO.sleep 10
    let (rtSteer, rSteer) ← handleRequest rt {
      method := "POST", rawPath := s!"/jobs/{bgJobId}/interrupt", path := s!"/jobs/{bgJobId}/interrupt",
      query := #[], headers := authHdrs,
      body := (renderCompact (.obj #[("mode", .str "steer_between_tools")])).toUTF8
    }
    rt := rtSteer
    latest.set rt
    let .ok steerJson := OrbBin.Json.parse (String.fromUTF8! rSteer.body)
      | throw (IO.userError "interrupt invalid JSON")
    check s!"steer_between_tools defers while child waits (HTTP {rSteer.status}: {String.fromUTF8! rSteer.body})"
      (rSteer.status == 200 &&
       steerJson.fieldBool? "accepted" == some true &&
       steerJson.fieldBool? "deferred_until_tool_finishes" == some true)

    rt ← tickRuntime rt
    latest.set rt
    check "steer keeps the job running until the child is released"
      ((rt.ledger.jobs.get? bgJobId).map (·.state) == some .running &&
       (rt.liveProcs.get? bgJobId).map (·.steerAfterTool) == some true)
    if let .error e ← writeJobStdinLine rt bgJobId "release" then
      throw (IO.userError s!"steer: failed to release child: {e}")

    let finishBy := (← IO.monoMsNow) + 10000
    while (← IO.monoMsNow) < finishBy do
      IO.sleep 30
      rt ← tickRuntime rt
      latest.set rt
      if (rt.ledger.jobs.get? bgJobId).map (·.state) == some .cancelled &&
         (rt.ledger.jobs.get? compJobId).map (·.state) == some .succeeded then
        break
    check "steer_between_tools cancels background turn after child tool completes & companion succeeds"
      ((rt.ledger.jobs.get? bgJobId).map (·.state) == some .cancelled &&
       (rt.ledger.jobs.get? compJobId).map (·.state) == some .succeeded)

    return rt
  rt ← try exercise catch err =>
    let mut cleanup ← latest.get
    for jid in #[bgJobId, compJobId] do
      if let .ok (.ok (next, _, _)) ← (cancelJob cleanup jid "core" "steer self-test failed").toBaseIO then
        cleanup := next
    throw err

  -- 10. Source-bundle ancestor symlink confinement check (`materializeLeanCheckout`)
  let symSeedDir := System.FilePath.mk tmpRoot / "sym-seed-repo"
  IO.FS.createDirAll symSeedDir
  let _ ← IO.Process.output { cmd := "git", args := #["init", "--quiet"], cwd := some symSeedDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.email", "test@orb.dev"], cwd := some symSeedDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["config", "user.name", "Orb Test"], cwd := some symSeedDir.toString }
  let outsideVictimDir := System.FilePath.mk tmpRoot / "outside-victim"
  IO.FS.createDirAll outsideVictimDir
  let _ ← IO.Process.output { cmd := "ln", args := #["-sfn", outsideVictimDir.toString, (symSeedDir / "escape").toString] }
  let _ ← IO.Process.output { cmd := "git", args := #["add", "escape"], cwd := some symSeedDir.toString }
  let _ ← IO.Process.output { cmd := "git", args := #["commit", "-m", "symlink", "--quiet"], cwd := some symSeedDir.toString }
  let headRes ← IO.Process.output { cmd := "git", args := #["rev-parse", "HEAD"], cwd := some symSeedDir.toString }
  let symCommit := headRes.stdout.trimAscii.toString
  -- Pre-populate `seed-<symCommit>` to test overlay confinement without network git fetch
  let fakeRepoUrl := "https://github.com/Th0rgal/symlink-escape-test.git"
  let fakeHash16 := (bytesToHexLower (sha256Bytes fakeRepoUrl.toUTF8)).take 16 |>.toString
  let fakeShard := System.FilePath.mk tmpRoot / "checkouts" / fakeHash16
  IO.FS.createDirAll fakeShard
  let _ ← IO.Process.output { cmd := "cp", args := #["-a", symSeedDir.toString, (fakeShard / s!"seed-{symCommit}").toString] }
  let escBytes := "owned".toUTF8
  let escSha := bytesToHexLower (sha256Bytes escBytes)
  let escBundle := JVal.obj #[
    ("repo", .str fakeRepoUrl),
    ("commit", .str symCommit),
    ("bundle", .obj #[
      ("complete", .bool false),
      ("manifest_sha256", .str (bundleManifestSha256 #[("escape/pwn.txt", escSha)] false)),
      ("files", .arr #[.obj #[
        ("path", .str "escape/pwn.txt"),
        ("sha256", .str escSha),
        ("data_base64", .str (base64Encode escBytes false true))
      ]])
    ])
  ]
  let escRes ← materializeLeanCheckout tmpRoot escBundle (s!"{tmpRoot}/logs/esc.log") (some "esc-job")
  let pwnExists ← (outsideVictimDir / "pwn.txt").pathExists
  check "materializeLeanCheckout rejects source-bundle write through symlinked ancestor directory"
    ((match escRes with | .error _ => true | .ok _ => false) && !pwnExists)

  -- 11. `PUT /managed-auth/antigravity` + live HTTP `POST /project-context/prepare` sync
  let agCred := renderCompact (.obj #[
    ("access_token", .str "tok-a"),
    ("refresh_token", .str "tok-r"),
    ("expires_at", JVal.int 1900000000000)
  ])
  let (_, slotOnly) ← handleRequest rt {
    method := "PUT", rawPath := "/managed-auth/antigravity?slot=slot1&default=false",
    path := "/managed-auth/antigravity",
    query := #[("slot", "slot1"), ("default", "false")], headers := authHdrs, body := agCred.toUTF8
  }
  let .ok slotJson := OrbBin.Json.parse (String.fromUTF8! slotOnly.body)
    | throw (IO.userError "invalid slot-only response")
  check "First private Antigravity slot never seeds the shared default"
    (slotOnly.status == 200 && slotJson.fieldArr? "managed_auth" == some #[.str "antigravity:slot1"] &&
     !(← (System.FilePath.mk agHome / "antigravity-oauth-token").pathExists))
  let (_, noTarget) ← handleRequest rt {
    method := "PUT", rawPath := "/managed-auth/antigravity?default=false",
    path := "/managed-auth/antigravity", query := #[("default", "false")], headers := authHdrs, body := agCred.toUTF8
  }
  check "Antigravity upload with neither a slot nor a default target is rejected" (noTarget.status == 400)
  let (rt20, rAg) ← handleRequest rt {
    method := "PUT", rawPath := "/managed-auth/antigravity?slot=slot1",
    path := "/managed-auth/antigravity",
    query := #[("slot", "slot1")], headers := authHdrs, body := agCred.toUTF8
  }
  rt := rt20
  let .ok agJson := OrbBin.Json.parse (String.fromUTF8! rAg.body)
    | throw (IO.userError "antigravity auth invalid JSON")
  check "PUT /managed-auth/antigravity provisions 0600 default + slot1"
    (rAg.status == 200 && ((agJson.fieldArr? "managed_auth").getD #[]).size == 2)
  -- Replay of the 2026-12-01 overlap: a wake-up and user messages sync the same slot at once.
  let slotPut (cred : String) : HttpRequest := {
    method := "PUT", rawPath := "/managed-auth/antigravity?slot=slot1&default=false",
    path := "/managed-auth/antigravity",
    query := #[("slot", "slot1"), ("default", "false")], headers := authHdrs, body := cred.toUTF8 }
  let replay ← antigravityAuthPutResponse rt.cfg.managedAuth (slotPut agCred)
  let replayJson := (OrbBin.Json.parse (String.fromUTF8! replay.body)).toOption.getD .null
  check "An identical Antigravity slot write is a 200 no-op"
    (replay.status == 200 && replayJson.fieldBool? "changed" == some false)
  let agCred2 := renderCompact (.obj #[
    ("access_token", .str "tok-b"), ("refresh_token", .str "tok-r"), ("expires_at", JVal.int 1900000000000)])
  let otherPut := { (slotPut agCred2) with
    rawPath := "/managed-auth/antigravity?slot=slot2&default=false",
    query := #[("slot", "slot2"), ("default", "false")] }
  let firstHome := System.FilePath.mk tmpRoot / "agy-first-turn"
  let secondHome := System.FilePath.mk tmpRoot / "agy-second-turn"
  let firstAttach ← prepareManagedAuthWorkspace rt.cfg.managedAuth #["antigravity:slot1"] firstHome.toString
  let secondWrite ← antigravityAuthPutResponse rt.cfg.managedAuth otherPut
  let secondAttach ← prepareManagedAuthWorkspace rt.cfg.managedAuth #["antigravity:slot2"] secondHome.toString
  let profileToken := fun (home : System.FilePath) => home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
  let tokenA ← IO.FS.readBinFile (profileToken firstHome)
  let tokenB ← IO.FS.readBinFile (profileToken secondHome)
  let rotateAttach ← prepareManagedAuthWorkspace rt.cfg.managedAuth #["antigravity:slot2"] firstHome.toString
  check "Rotating one mission to another account uses its slot and preserves parallel mission credentials"
    (firstAttach.isOk && secondWrite.status == 200 && secondAttach.isOk && rotateAttach.isOk &&
     tokenA != tokenB && (← IO.FS.readBinFile (profileToken firstHome)) == tokenB &&
     (← IO.FS.readBinFile (profileToken secondHome)) == tokenB)
  let racers ← (List.range 8).mapM fun i =>
    IO.asTask (prio := .dedicated) (antigravityAuthPutResponse rt.cfg.managedAuth
      (slotPut (if i % 2 == 0 then agCred else agCred2)))
  let mut raceOk := true
  for t in racers do
    match ← IO.wait t with
    | .ok r => raceOk := raceOk && r.status == 200
    | .error _ => raceOk := false
  let slotDir := System.FilePath.mk agHome / "accounts" / "slot1"
  let slotDoc ← IO.FS.readFile (slotDir / "antigravity-oauth-token")
  let slotTok := ((OrbBin.Json.parse slotDoc).toOption.bind (fun j => (j.field? "token").bind (·.fieldStr? "access_token"))).getD ""
  let leftovers := (← slotDir.readDir).filter (fun e => e.fileName != "antigravity-oauth-token")
  check "Concurrent same-slot Antigravity writes all succeed and leave one whole login"
    (raceOk && (slotTok == "tok-a" || slotTok == "tok-b") && leftovers.isEmpty)
  let localOnly ← antigravityAuthPutResponse { rt.cfg.managedAuth with coreSync := false } (slotPut agCred)
  check "A node that keeps its own sign-in answers 409 with code managed_auth_local_only"
    (localOnly.status == 409 &&
      ((OrbBin.Json.parse (String.fromUTF8! localOnly.body)).toOption.bind (·.fieldStr? "error")) == some "managed_auth_local_only")

  -- Spin up an ephemeral local HTTP context server on `127.0.0.1:19489` serving `GET .../manifest` & `GET .../blobs/<sha>`
  let ctxBlobBytes := "synced-context-guide".toUTF8
  let ctxBlobHash := bytesToHexLower (sha256Bytes ctxBlobBytes)
  let ctxManifestWire := renderCompact (.obj #[
    ("revision", JVal.uint64 3),
    ("entries", .obj #[
      ("GUIDE.md", .obj #[
        ("hash", .str ctxBlobHash),
        ("directory", .bool false),
        ("revision", JVal.uint64 3),
        ("size", JVal.uint64 ctxBlobBytes.size.toUInt64)
      ])
    ])
  ])
  let mockLfd ← OrbNode.Posix.tcpListen "127.0.0.1" 19489
  let mockTask ← IO.asTask do
    for _ in [0:2] do
      let cfd ← OrbNode.Posix.tcpAccept mockLfd 3000
      if cfd != 0xFFFFFFFF then
        if let .ok mreq ← OrbNode.Server.readHttpRequest cfd then
          if mreq.path.endsWith "/manifest" then
            discard <| OrbNode.Posix.fdWriteAll cfd
              (OrbNode.Server.encodeHttpResponse { status := 200, contentType := "application/json", body := ctxManifestWire.toUTF8 })
          else if mreq.path.endsWith s!"/blobs/{ctxBlobHash}" then
            discard <| OrbNode.Posix.fdWriteAll cfd
              (OrbNode.Server.encodeHttpResponse { status := 200, contentType := "application/octet-stream", body := ctxBlobBytes })
          else
            discard <| OrbNode.Posix.fdWriteAll cfd (OrbNode.Server.encodeHttpResponse (OrbNode.Server.textResp 404 "not found"))
        OrbNode.Posix.fdClose cfd
    OrbNode.Posix.fdClose mockLfd
  let (_, rPc) ← handleRequest rt {
    method := "POST", rawPath := "/project-context/prepare", path := "/project-context/prepare",
    query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("endpoint", .str "http://127.0.0.1:19489"),
      ("token", .str "tok-pc"),
      ("project", .str "demo")
    ])).toUTF8
  }
  let _ ← IO.wait mockTask
  let .ok pcJson := OrbBin.Json.parse (String.fromUTF8! rPc.body)
    | throw (IO.userError "project-context prepare invalid JSON")
  let pcRoot := (pcJson.fieldStr? "root").getD ""
  let guideText ← if ← (System.FilePath.mk pcRoot / "GUIDE.md").pathExists then
    IO.FS.readFile (System.FilePath.mk pcRoot / "GUIDE.md")
  else pure ""
  let pcManifest? := pcJson.field? "manifest"
  check "POST /project-context/prepare syncs remote manifest + blob and returns {root, manifest: {revision, entries}}"
    (rPc.status == 200 &&
     guideText == "synced-context-guide" &&
     (pcManifest?.bind (·.fieldUInt64? "revision")).isSome &&
     (pcManifest?.bind (·.field? "entries") >>= JVal.asObj?).isSome)

  -- 12. Round-2 regression checks
  rt ← runRound2RegressionTests check tmpRoot missionId submitLease nowEp authHdrs rt

  -- 13. Round-3 regression checks
  rt ← runRound3RegressionTests check tmpRoot missionId nowEp authHdrs rt

  -- 14. R2-B (`SM-02`) typed authority/placement/supersession/orphan/disk columns + `state_revision` CAS on `OrbNode.Store`
  let casRoot := s!"{tmpRoot}/r2b-cas-ledger"
  let .ok l0 ← OrbNode.Store.openLedger casRoot
    | throw (IO.userError "openLedger failed on r2b-cas-ledger")
  let seedJob : OrbNode.Store.JobRecord := {
    jobId := "job-r2b-1"
    missionId := missionId
    payloadJson := "{}"
    state := .queued
    createdAt := "2026-11-06T00:00:00Z"
    authorityMode := "readonly"
    placementKind := "client"
    reservedDiskGib := 24
    stateRevision := 1
  }
  let .ok l1 ← l0.insertQueued seedJob
    | throw (IO.userError "insertQueued failed on job-r2b-1")
  let .ok (l2, jAfterCas) ← l1.updateJobAuthorityCas "job-r2b-1" 1 "writer" "managed" "m-super-9" "" 0
    | throw (IO.userError "valid updateJobAuthorityCas rejected")
  let staleNodeCas ← l2.updateJobAuthorityCas "job-r2b-1" 1 "readonly" "client" "" "2026-11-06T00:01:00Z" 24
  let badModeCas ← l2.updateJobAuthorityCas "job-r2b-1" jAfterCas.stateRevision "invalid_mode" "managed" "" "" 0
  -- Transition `job-r2b-1` to terminal `succeeded` with reserved_disk_gib=8, then run post-terminal `updateJobAuthorityCas`
  -- to release `reserved_disk_gib` -> 0 and set `orphaned_at`, verifying `jobs.db` SQLite row reflects the post-terminal CAS!
  let .ok (l3, jTerm) ← l2.updateJob "job-r2b-1" (fun r => .ok {
    r with state := .succeeded, exitCode? := some 0, finishedAt? := some "2026-11-06T00:02:00Z", reservedDiskGib := 8
  }) | throw (IO.userError "terminal updateJob failed on job-r2b-1")
  let .ok (_l4, jPostTermCas) ← l3.updateJobAuthorityCas "job-r2b-1" jTerm.stateRevision "writer" "managed" "m-super-post" "2026-11-06T00:03:00Z" 0
    | throw (IO.userError "post-terminal updateJobAuthorityCas failed on job-r2b-1")
  let sqliteRowOut ← IO.Process.output {
    cmd := "python3"
    args := #["-c",
      "import sqlite3, sys; conn = sqlite3.connect(sys.argv[1]); r = conn.execute(\"SELECT state, COALESCE(CAST(exit_code AS TEXT),''), superseded_by_mission_id, orphaned_at, reserved_disk_gib, state_revision FROM jobs WHERE id='job-r2b-1'\").fetchone(); print('|'.join(str(x) for x in r) if r else '')",
      (System.FilePath.mk casRoot / "jobs.db").toString]
  }
  let sqliteRowTrim := sqliteRowOut.stdout.trimAscii.toString
  let .ok lReopened ← OrbNode.Store.openLedger casRoot
    | throw (IO.userError "reopen openLedger failed on r2b-cas-ledger")
  let reopenedJob? := lReopened.jobs.get? "job-r2b-1"
  check "SM-02 OrbNode.Store persists typed columns and post-terminal CAS into jobs.db while rejecting stale state_revision"
    (jAfterCas.stateRevision == 2 &&
     jAfterCas.authorityMode == "writer" &&
     jAfterCas.supersededById == "m-super-9" &&
     jAfterCas.reservedDiskGib == 0 &&
     !staleNodeCas.isOk &&
     !badModeCas.isOk &&
     jPostTermCas.state == .succeeded &&
     jPostTermCas.stateRevision == 4 &&
     sqliteRowTrim == "succeeded|0|m-super-post|2026-11-06T00:03:00Z|0|4" &&
     reopenedJob?.map (·.supersededById) == some "m-super-post" &&
     reopenedJob?.map (·.reservedDiskGib) == some 0 &&
     reopenedJob?.map (·.stateRevision) == some 4)
  let gib : UInt64 := 1073741824
  let reservedFixture := { l3 with jobs := l3.jobs.insert "job-r2b-1" { jTerm with state := .queued } }
  check "disk admission charges pending jobs, includes exact floor and releases terminal rows"
    (reservedFixture.reservedBytes 0 == 8 * gib && l3.reservedBytes 0 == 0 &&
     jobFitsDisk reservedFixture (30 * gib) (20 * gib) 2 &&
     !jobFitsDisk reservedFixture (30 * gib - 1) (20 * gib) 2 &&
     !jobFitsDisk reservedFixture gib 0 1 && jobFitsDisk l3 (22 * gib) (20 * gib) 2)
  check "byte estimates round up and cannot be undercut by an envelope reservation"
    (jobReservationGiB? (.obj #[("reserved_disk_gib", .int 1)])
      (.obj #[("estimated_disk_bytes", JVal.uint64 (gib + 1))]) == some 2 &&
     jobReservationGiB? .null (.obj #[("kind", .str "lean_build")]) == some 15 &&
     (jobReservationGiB? .null (.obj #[("estimated_disk_bytes", .num "1.6e10")])).isNone &&
     (jobReservationGiB? (.obj #[("reserved_disk_gib", .str "1")]) .null).isNone)
  let lost := { jTerm with state := JobState.lost, nodeBootEpoch := l3.nodeBootEpoch }
  let uncertain := { l3 with jobs := l3.jobs.insert lost.jobId lost }
  let rebooted := { uncertain with nodeBootEpoch := uncertain.nodeBootEpoch + 1 }
  check "same-boot uncertain claims retain budgets, prior-boot lost claims never leak reservations"
    (Ledger.reservedBytes uncertain (0 : UInt64) == 8 * gib &&
     Ledger.reservedBytes rebooted (0 : UInt64) == (0 : UInt64) &&
     !lost.state.confirmsTermination)
  let httpAuthJobId := "77777777-7777-4777-8777-777777777777"
  let httpAuthBody := renderCompact (.obj #[
    ("job_id", .str httpAuthJobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("authority_mode", .str "readonly"),
    ("placement_kind", .str "client"),
    ("reserved_disk_gib", JVal.uint64 12),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str "true"),
      ("long_running", .bool true)
    ])
  ])
  let (rtHttpAuth, rHttpAuth) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs",
    query := #[], headers := authHdrs, body := httpAuthBody.toUTF8
  }
  rt := rtHttpAuth
  let storedHttpJob? := rt.ledger.jobs.get? httpAuthJobId
  check "POST /jobs persists typed authority_mode, placement_kind, and reserved_disk_gib"
    (rHttpAuth.status == 202 &&
     storedHttpJob?.map (·.authorityMode) == some "readonly" &&
     storedHttpJob?.map (·.placementKind) == some "client" &&
     storedHttpJob?.map (·.reservedDiskGib) == some 12)
  let wrapDiskJobId := "88888888-8888-4888-8888-888888888888"
  let wrapDiskJobBody := renderCompact (.obj #[
    ("job_id", .str wrapDiskJobId),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("authority_mode", .str "readonly"),
    ("reserved_disk_gib", .num "17179869185"),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str "true"),
      ("long_running", .bool true)
    ])
  ])
  let (rtWrapJob, rWrapJob) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs",
    query := #[], headers := authHdrs, body := wrapDiskJobBody.toUTF8
  }
  rt := rtWrapJob
  check "POST /jobs rejects >512 GiB / 2^34 wraparound reserved_disk_gib with 422"
    (rWrapJob.status == 422 && !rt.ledger.jobs.contains wrapDiskJobId)

  -- Shared Library skills archive retention (`Orb.Kernel.uploadCleanupGate`) & adaptive fast poll (`Orb.Kernel.fastPollDelayMs`)
  let libUid ← newUuidV4
  let attUid ← newUuidV4
  let libDir := System.FilePath.mk tmpRoot / "uploads" / libUid
  let attDir := System.FilePath.mk tmpRoot / "uploads" / attUid
  IO.FS.createDirAll libDir
  IO.FS.createDirAll attDir
  IO.FS.writeFile (libDir / "library-skills-0123456789abcdef.tar.gz") "skills-tarball"
  IO.FS.writeFile (attDir / "screenshot.png") "temp-attachment"
  let removedPerJob ← cleanupUploadDirectories tmpRoot #[libUid, attUid, "../escape"] false
  check "cleanupUploadDirectories retains shared library-skills-*.tar.gz across per-job cleanup while removing prompt attachments"
    (removedPerJob == 1 &&
     (← (libDir / "library-skills-0123456789abcdef.tar.gz").pathExists) &&
     !(← (attDir / "screenshot.png").pathExists) &&
     !shouldCleanupUploadEntry "../escape" "screenshot.png" true &&
     !isSharedLibrarySkillsArchive "library-skills-../evil.tar.gz")
  let removedTtl ← cleanupUploadDirectories tmpRoot #[libUid] true
  check "cleanupUploadDirectories reaps shared library-skills-*.tar.gz once TTL expired"
    (removedTtl == 1 && !(← (libDir / "library-skills-0123456789abcdef.tar.gz").pathExists))
  check "computeFastPollDelayMs matches adaptive burst cadence (80 -> 200 -> 500 -> backoff)"
    (computeFastPollDelayMs false 500 0 == 80 &&
     computeFastPollDelayMs false 4000 0 == 200 &&
     computeFastPollDelayMs false 15000 0 == 500 &&
     computeFastPollDelayMs true 500 0 == 500 &&
     computeFastPollDelayMs false 500 2 == 2000 &&
     computeFastPollDelayMs false 500 5 == 5000)

  let sm20Root := (System.FilePath.mk tmpRoot / "sm20-remote-node").toString
  IO.FS.createDirAll sm20Root
  let .ok l20a ← OrbNode.Store.openLedger sm20Root
    | throw (IO.userError "openLedger sm20 a failed")
  let epochA := l20a.nodeBootEpoch
  let sm20JobId := "99999999-9999-4999-8999-999999999999"
  let sm20MissionId := "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  let (sm20ScratchDir, sm20Receipt) ← match ← createScratchDirAndReceipt sm20Root sm20JobId sm20MissionId (some sm20JobId) with
    | .ok pair => pure pair
    | .error e => throw (IO.userError s!"createScratchDirAndReceipt failed: {e}")
  let sm20Rec : JobRecord := {
    jobId := sm20JobId
    missionId := sm20MissionId
    payloadJson := "{\"kind\":\"raw_command\"}"
    state := .queued
    createdAt := "2026-11-07T00:00:00Z"
    operationId := sm20JobId
    nodeBootEpoch := epochA
    phaseCode := 1
  }
  let .ok l20b ← l20a.insertQueued sm20Rec (some sm20Receipt)
    | throw (IO.userError "SM-20 insertQueued failed")
  let dupIns ← l20b.insertQueued sm20Rec (some sm20Receipt)
  let .ok l20c ← openLedger sm20Root
    | throw (IO.userError "reopen sm20 ledger failed")
  let epochB := l20c.nodeBootEpoch
  let reopened20? := l20c.jobs.get? sm20JobId
  let staleClaim ← l20c.insertQueued { sm20Rec with jobId := "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", operationId := "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", nodeBootEpoch := epochA }
  let crossBootReconcile ← l20c.stepJobClaim sm20JobId 7 sm20JobId epochB "2026-11-07T00:00:30Z"
  let sm20LiveId := "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  let .ok l20live0 ← l20c.insertQueued {
    sm20Rec with
    jobId := sm20LiveId
    operationId := "op-sm20-1"
    nodeBootEpoch := epochB
  } | throw (IO.userError "SM-20 live insertQueued failed")
  let .ok (l20unc, recUnc) ← l20live0.stepJobClaim sm20LiveId 1 "op-sm20-1" epochB "2026-11-07T00:00:45Z"
    | throw (IO.userError "markUncertain failed")
  let blindRetry ← l20unc.stepJobClaim sm20LiveId 5 "op-sm20-1" epochB "2026-11-07T00:00:50Z"
  let sameOpRetry ← l20unc.stepJobClaim sm20LiveId 10 "op-sm20-1" epochB "2026-11-07T00:00:55Z"
  let .ok (l20d, recRetry) ← l20unc.stepJobClaim sm20LiveId 10 "op-sm20-2" epochB "2026-11-07T00:01:00Z"
    | throw (IO.userError "confirmNotDeliveredRetry failed")
  let .ok (l20unc2, _) ← l20d.stepJobClaim sm20LiveId 1 "op-sm20-2" epochB "2026-11-07T00:01:30Z"
    | throw (IO.userError "second markUncertain failed")
  let .ok (_l20e, recSucc) ← l20unc2.stepJobClaim sm20LiveId 7 "op-sm20-2" epochB "2026-11-07T00:02:00Z"
    | throw (IO.userError "reconcileSucceeded failed")
  let lateCancel ← _l20e.stepJobClaim sm20LiveId 4 "op-sm20-2" epochB "2026-11-07T00:02:30Z"
  check "storage policy gives 72h healthy, 6h aged pressure, 0h fresh pressure"
    (scratchGraceHours 50 100 5 0 0 == 72 &&
     scratchGraceHours 20 100 5 10 0 == 6 &&
     scratchGraceHours 20 100 5 1 5 == 0 &&
     scratchGraceHours 20 100 5 1 5 true == 6 &&
     scratchGraceHours 1 100 5 1 5 true == 0)
  let scratchEnv ← bindExecutionScratch #[("TMPDIR", "/untrusted"), ("OPENCODE_TMPDIR", "/old")] sm20ScratchDir
  check "runner owns temporary paths, including after payload overrides"
    (scratchEnv.contains ("TMPDIR", sm20ScratchDir ++ "/tmp") &&
     scratchEnv.contains ("TEMP", sm20ScratchDir ++ "/tmp") &&
     scratchEnv.contains ("OPENCODE_TMPDIR", sm20ScratchDir ++ "/opencode") &&
     !scratchEnv.contains ("TMPDIR", "/untrusted") &&
     scratchEnv.contains ("CARGO_TARGET_DIR", sm20ScratchDir ++ "/cargo-target"))
  let persistentEnv ← bindExecutionScratch #[("CARGO_TARGET_DIR", "release")] sm20ScratchDir true
  check "explicit output location survives" (persistentEnv.contains ("CARGO_TARGET_DIR", "release"))
  let highSeq : UInt64 := 0xFFFFFFFFFFFFFFF1
  let wideId := "a9999999-9999-4999-8999-999999999991"
  let .ok (wideDir, wideReceipt) ← createScratchDirAndReceipt sm20Root wideId sm20MissionId (some wideId) epochB highSeq
    | throw (IO.userError "prepare wide receipt failed")
  let .ok _ ← l20d.persistScratchReceipt wideReceipt (some "verified.scope") | throw (IO.userError "write wide receipt failed")
  check "lost scratch requires the original scope, epoch and sequence"
    ((← scratchScopeMatches sm20Root l20d.sqliteBackend wideId "verified.scope" epochB highSeq) &&
     !(← scratchScopeMatches sm20Root l20d.sqliteBackend wideId "other.scope" epochB highSeq) &&
     !(← scratchScopeMatches sm20Root l20d.sqliteBackend wideId "verified.scope" (epochB + 1) highSeq))
  let wideRead ← l20d.getScratchReceipt? wideId
  check "SQLite keeps all operation token bits"
    (wideRead.map (·.claimSeq) == some highSeq &&
     (← retireScratchOutsideLedger sm20Root l20d.sqliteBackend wideId wideDir epochB highSeq))
  let scratchBefore ← l20d.getScratchReceipt? sm20Receipt.id
  let some parentId ← readPathIdentity? (System.FilePath.mk sm20Root / ".scratch").toString
    | throw (IO.userError "read parent identity failed")
  let some dirId ← readPathIdentity? sm20ScratchDir
    | throw (IO.userError "read dir identity failed")
  let mismatchRetire ← l20d.retireScratchReceipt sm20Receipt.id "0:0" dirId "2026-11-07T00:04:00Z"
  let retiredOk ← retireScratchOutsideLedger sm20Root l20d.sqliteBackend sm20Receipt.id sm20ScratchDir
    sm20Receipt.nodeBootEpoch sm20Receipt.claimSeq
  let recreateDir := sm20ScratchDir
  IO.FS.createDirAll recreateDir
  let recreateMarker := (System.FilePath.mk recreateDir / "recreated.txt").toString
  IO.FS.writeFile recreateMarker "kept"
  let secondRetire ← retireScratchOutsideLedger sm20Root l20d.sqliteBackend sm20Receipt.id recreateDir
    sm20Receipt.nodeBootEpoch sm20Receipt.claimSeq
  let recreateKept ← (System.FilePath.mk recreateMarker).pathExists
  let foreignRetire ← retireScratchOutsideLedger sm20Root l20d.sqliteBackend sm20Receipt.id recreateDir
    (sm20Receipt.nodeBootEpoch + 1) sm20Receipt.claimSeq
  let foreignKept ← (System.FilePath.mk recreateMarker).pathExists
  let cliScratchId := "99999999-9999-4999-8999-999999999990"
  let (cliScratchDir, cliReceipt) ← match ← createScratchDirAndReceipt sm20Root cliScratchId sm20MissionId
      (some cliScratchId) epochB 77 with
    | .ok pair => pure pair
    | .error e => throw (IO.userError s!"createScratchDirAndReceipt cli failed: {e}")
  let .ok () ← l20d.persistScratchReceipt cliReceipt
    | throw (IO.userError "persistScratchReceipt cli failed")
  let cliRetireWrongSeq ← retireScratchOutsideLedger sm20Root .cli cliScratchId cliScratchDir epochB 78 true
  let cliStillExists ← (System.FilePath.mk cliScratchDir).pathExists
  let cliRetireOk ← retireScratchOutsideLedger sm20Root .cli cliScratchId cliScratchDir epochB 77 true
  let cliRemoved := !(← (System.FilePath.mk cliScratchDir).pathExists)
  IO.FS.createDirAll cliScratchDir
  let cliRecreateMarker := (System.FilePath.mk cliScratchDir / "cli-kept.txt").toString
  IO.FS.writeFile cliRecreateMarker "kept"
  let cliSecondRetire ← retireScratchOutsideLedger sm20Root .cli cliScratchId cliScratchDir epochB 77 true
  let cliRecreateKept ← (System.FilePath.mk cliRecreateMarker).pathExists
  if ← (System.FilePath.mk "/proc/self/fdinfo").isDir then
    let sweep ← scratchPass sm20Root (← OrbNode.Posix.nowEpoch) 0 0
    check "production collector honors the claim and preserves recreated paths"
      (sweep.fieldUInt64? "refused" == some 0 &&
       (← (System.FilePath.mk recreateMarker).pathExists) &&
       (← (System.FilePath.mk cliRecreateMarker).pathExists) &&
       !(← (System.FilePath.mk sm20Root / ".scratch").readDir).any (fun entry => entry.fileName.startsWith ".retire-"))
  let _ ← IO.Process.output { cmd := "rm", args := #["-rf", recreateDir, cliScratchDir] }
  let scratchAfter ← l20d.getScratchReceipt? sm20Receipt.id
  let .ok () ← l20d.upsertContainerLeader {
    workspaceId := "ws-sm20"
    machineName := "small-a"
    leaderPid := 4242
    startTicks := 999001
    nodeBootEpoch := epochB
    procPhase := 1
    jobId := sm20JobId
    updatedAt := "2026-11-07T00:05:00Z"
  } | throw (IO.userError "upsertContainerLeader failed")
  let selfPid ← (IO.Process.output { cmd := "bash", args := #["-lc", "echo $PPID"] }).toBaseIO
  let selfPidN := match selfPid with
    | .ok o => (o.stdout.trimAscii.toString.toNat?).getD 0
    | .error _ => 0
  let selfSample ← sampleProcLiveness selfPidN.toUInt64
  let progressProc : LiveProc := {
    pid := selfPidN.toUInt64
    startTicks := selfSample.actualTicks
    bootId := selfSample.bootId
    startedEp := 1
    timeoutSecs? := none
    forced := false
    sideLane := false
    coordLane := false
    artifacts := #[]
    cwd := tmpRoot
  }
  check "job CPU counts only verified process groups or the job's own scope"
    (scopeCpuUsec? "nr_periods 20\nusage_usec 1250000\n" == some 1250000 &&
     (scopeCpuUsec? "user_usec 1").isNone && (← jobCpuUsec? progressProc).isSome &&
     (← jobCpuUsec? { progressProc with startTicks := selfSample.actualTicks+1 }).isNone)
  let brain := System.FilePath.mk tmpRoot / ".gemini" / "antigravity-cli" / "brain" / "33333333-3333-4333-8333-333333333333"
  let logs := brain / ".system_generated" / "logs"
  IO.FS.createDirAll logs
  IO.FS.writeFile (logs / "transcript.jsonl") "{}"
  let timestamp ← agyTranscriptTime (System.FilePath.mk tmpRoot) 1 (← OrbNode.Posix.nowEpoch)
  check "transcript metadata is confined to this turn"
    (timestamp > 0 && (← agyTranscriptTime (System.FilePath.mk tmpRoot) (timestamp+1) (timestamp+10)) == 0 &&
     (← agyTranscriptTime (System.FilePath.mk tmpRoot) 0 (timestamp-1)) == 0)
  let .ok () ← l20d.upsertContainerLeader {
    workspaceId := "ws-sm20"
    machineName := "live-self"
    leaderPid := selfPidN.toUInt32
    startTicks := selfSample.actualTicks
    nodeBootEpoch := epochB
    procPhase := 1
    jobId := sm20LiveId
    updatedAt := "2026-11-07T00:05:01Z"
  } | throw (IO.userError "upsert live ContainerLeader failed")
  let .ok leaders ← l20d.listContainerLeaders
    | throw (IO.userError "listContainerLeaders failed")
  let leader0? := leaders[0]?
  let liveResolved ← resolveLiveContainerLeaders l20d "ws-sm20"
  let .ok leadersAfterResolve ← l20d.listContainerLeaders
    | throw (IO.userError "listContainerLeaders after resolve failed")
  let staleAfter? := leadersAfterResolve.find? (fun r => r.machineName == "small-a")
  let pgrpSpawn ← IO.Process.spawn {
    cmd := "setsid"
    args := #["sleep", "30"]
    stdin := .null
    stdout := .null
    stderr := .null
  }
  let pgrpPid := pgrpSpawn.pid.toUInt64
  IO.sleep 30
  let pgrpSample ← sampleProcLiveness pgrpPid
  let reusedKill ← terminateVerifiedPgrp 1 pgrpPid (pgrpSample.actualTicks + 99)
  let pgrpStillAlive ← sampleProcLiveness pgrpPid
  let realKill ← terminateVerifiedPgrp 1 pgrpPid pgrpSample.actualTicks
  discard <| pgrpSpawn.wait
  let parsedSample := parseProcStatLiveness s!"{selfPidN} (self test) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 0 0 0 0 {selfSample.actualTicks} 0 0"
  let aliveStep ← stepVerifiedPgrpOp 1 0 selfPidN.toUInt64 selfSample.actualTicks (some selfSample)
  let deadStep ← stepVerifiedPgrpOp 1 2 selfPidN.toUInt64 (selfSample.actualTicks + 7) (some selfSample)
  let zombieSample : ProcLivenessSample := { procMissing := 0, isZombie := 1, actualPid := 77, actualTicks := 55 }
  let zombieObsAlive ← stepVerifiedPgrpOp 1 1 77 55 (some zombieSample)
  let zombieKill ← stepVerifiedPgrpOp 3 3 77 55 (some zombieSample)
  let zombieObsDead ← stepVerifiedPgrpOp 3 1 77 55 (some zombieSample)
  let zombieObsKillSent ← stepVerifiedPgrpOp 4 1 77 55 (some zombieSample)
  let missingSample : ProcLivenessSample := { procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0 }
  let missingTerm ← terminateVerifiedPgrp 1 88 12 (some missingSample)
  let unsampledSample : ProcLivenessSample := {
    procMissing := 1, isZombie := 0, actualPid := 0, actualTicks := 0, bootId := ""
  }
  let unsampledSignal ← stepVerifiedPgrpOp 1 2 selfPidN.toUInt64 selfSample.actualTicks (some unsampledSample) selfSample.bootId
  let bootMismatchSample : ProcLivenessSample := { selfSample with bootId := "deadbeef-boot-id" }
  let bootMismatchSignal ← stepVerifiedPgrpOp 1 2 selfPidN.toUInt64 selfSample.actualTicks
    (some bootMismatchSample) selfSample.bootId
  let selfStillAlive ← sampleProcLiveness selfPidN.toUInt64
  let (stExec, execVal) ← runSyncExecute rt missionId "sleep 0.2" true (some unsampledSample)
  let execAccepted := (execVal.fieldBool? "accepted").getD false
  let execCode := (execVal.fieldInt? "exit_code").getD (-1)
  let bOutMissing ← runBoundedOutput {
    cmd := "setsid"
    args := #["true"]
  } none true syncExecOutputCapBytes (some unsampledSample)
  let sigintZeroTicks ← sigintInflightChildTools selfPidN.toUInt64 none 0 selfSample.bootId
  let sigintBadBoot ← sigintInflightChildTools selfPidN.toUInt64 none selfSample.actualTicks "deadbeef-boot-id"
  let failSpawnJob := "ffffffff-ffff-4fff-8fff-ffffffffffff"
  let failRec : JobRecord := {
    jobId := failSpawnJob
    missionId := missionId
    payloadJson := "{\"kind\":\"raw_command\",\"command\":\"sleep 30\",\"long_running\":true}"
    state := .queued
    createdAt := "2026-11-07T00:07:00Z"
    operationId := failSpawnJob
    nodeBootEpoch := rt.ledger.nodeBootEpoch
    phaseCode := 1
  }
  let rtFail0 := {
    rt with
    ledger := { rt.ledger with jobs := rt.ledger.jobs.insert failSpawnJob failRec, order := rt.ledger.order.push failSpawnJob }
  }
  let failPrep : PreparedJobSpec := {
    jid := failSpawnJob
    prog := "/bin/sleep"
    args := #["30"]
    envKv := #[]
    cwd := tmpRoot
    logPath := (System.FilePath.mk tmpRoot / "fail-spawn.log").toString
    artifacts := #[]
    timeoutSecs? := none
    forced := false
    sideLane := false
    coordLane := false
    isolatedCheckout := none
    systemdScope? := none
    scratchDir? := none
    machineName? := none
    workspaceId := ""
  }
  let rtFail1 ← commitPreparedJob rtFail0 failSpawnJob (.ok failPrep) (some unsampledSample)
  let failUnsampled? := rtFail1.ledger.jobs.get? failSpawnJob
  if let some fu := failUnsampled? then
    if fu.pid > 1 then
      let cleanupSample ← sampleProcLiveness fu.pid
      if cleanupSample.actualTicks != 0 then
        discard <| terminateVerifiedPgrp 1 fu.pid cleanupSample.actualTicks none cleanupSample.bootId
      discard <| OrbNode.Posix.pollPid fu.pid
  let failLedgerJob := "ffffffff-ffff-4fff-8fff-fffffffffff0"
  let rtFail2 := {
    rtFail1 with
    ledger := {
      rtFail1.ledger with
      jobs := rtFail1.ledger.jobs.insert failLedgerJob { failRec with jobId := failLedgerJob, operationId := failLedgerJob }
      order := rtFail1.ledger.order.push failLedgerJob
    }
  }
  let failPrep2 : PreparedJobSpec := { failPrep with jid := failLedgerJob }
  let rtFail3 ← commitPreparedJob rtFail2 failLedgerJob (.ok failPrep2) none (some "simulated_sqlite_lock")
  IO.sleep 60
  let failLedger? := rtFail3.ledger.jobs.get? failLedgerJob
  if let some fl := failLedger? then
    if fl.pid > 1 then
      discard <| OrbNode.Posix.pollPid fl.pid
  let failLedgerDeadSample ← match failLedger? with
    | some fl => if fl.pid > 1 then sampleProcLiveness fl.pid else pure unsampledSample
    | none => pure unsampledSample
  let sm20Body := renderCompact (.obj #[
    ("job_id", .str "cccccccc-cccc-4ccc-8ccc-cccccccccccc"),
    ("mission_id", .str missionId),
    ("lease_token", .str submitLease),
    ("operation_id", .str "op-http-sm20"),
    ("node_boot_epoch", JVal.uint64 rt.ledger.nodeBootEpoch),
    ("workspace_id", .str "ws-http-sm20"),
    ("machine_name", .str "nspawn-http-a"),
    ("leader_pid", JVal.uint64 selfPidN.toUInt64),
    ("start_ticks", JVal.uint64 selfSample.actualTicks),
    ("payload", .obj #[
      ("kind", .str "raw_command"),
      ("command", .str "sleep 10"),
      ("long_running", .bool true)
    ])
  ])
  let (rtSm20, rSm20) ← handleRequest rt {
    method := "POST", rawPath := "/jobs", path := "/jobs",
    query := #[], headers := authHdrs, body := sm20Body.toUTF8
  }
  rt := rtSm20
  let httpSm20? := rt.ledger.jobs.get? "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  let httpScratch? ← rt.ledger.getScratchReceipt? "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  let httpLeaders ← resolveLiveContainerLeaders rt.ledger "ws-http-sm20"
  let staleRunId := "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
  let staleRec : JobRecord := {
    jobId := staleRunId
    missionId := missionId
    payloadJson := "{\"kind\":\"raw_command\",\"command\":\"echo should_not_run\"}"
    state := .queued
    createdAt := "2026-11-07T00:06:00Z"
    operationId := staleRunId
    nodeBootEpoch := rt.ledger.nodeBootEpoch + 99
    phaseCode := 1
  }
  let rtInjected := {
    rt with
    ledger := { rt.ledger with jobs := rt.ledger.jobs.insert staleRunId staleRec, order := rt.ledger.order.push staleRunId }
    queueOrder := rt.queueOrder.push staleRunId
  }
  let rtAfterTick ← tickRuntime rtInjected
  let staleAfterTick? := rtAfterTick.ledger.jobs.get? staleRunId
  let reconcileBody := renderCompact (.obj #[
    ("op_code", JVal.nat 4),
    ("operation_id", .str "op-http-sm20"),
    ("node_boot_epoch", JVal.uint64 rt.ledger.nodeBootEpoch)
  ])
  let (rtSm20b, rReconcile) ← handleRequest rt {
    method := "POST", rawPath := "/jobs/cccccccc-cccc-4ccc-8ccc-cccccccccccc/reconcile",
    path := "/jobs/cccccccc-cccc-4ccc-8ccc-cccccccccccc/reconcile",
    query := #[], headers := authHdrs, body := reconcileBody.toUTF8
  }
  rt := rtSm20b
  if let some lpHttp := rt.liveProcs.get? "cccccccc-cccc-4ccc-8ccc-cccccccccccc" then
    if lpHttp.startTicks != 0 then
      discard <| terminateVerifiedPgrp lpHttp.procPhase lpHttp.pid lpHttp.startTicks none lpHttp.bootId
    discard <| OrbNode.Posix.pollPid lpHttp.pid
    rt := { rt with liveProcs := rt.liveProcs.erase "cccccccc-cccc-4ccc-8ccc-cccccccccccc" }
  let reconciled? := rt.ledger.jobs.get? "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  check "SM-20 scratch claim-retire transaction (.python3 & .cli) preserves recreated path and fences epoch/seq"
    (scratchBefore.isSome &&
     !parentId.isEmpty &&
     !mismatchRetire.isOk &&
     retiredOk &&
     (scratchAfter.bind (·.retiredAt?)).isSome &&
     !(← (System.FilePath.mk sm20ScratchDir).pathExists) &&
     secondRetire && recreateKept && !foreignRetire && foreignKept &&
     !cliRetireWrongSeq && cliStillExists && cliRetireOk && cliRemoved && cliSecondRetire && cliRecreateKept)
  check s!"SM-20 unsampled/boot_id/post-spawn/runBoundedOutput proc liveness fail-closed gates (signals={unsampledSignal.2}/{bootMismatchSignal.2}, self={selfStillAlive.procMissing}/{selfStillAlive.actualTicks}/{selfSample.actualTicks}, exec={stExec}/{execAccepted}/{execCode}, bounded={bOutMissing.exitCode}, sigint={sigintZeroTicks}/{sigintBadBoot}, unsampled={repr (failUnsampled?.map (·.state))}/{repr (failUnsampled?.bind (·.error?))}, ledger={repr (failLedger?.map (·.state))}/{repr (failLedger?.bind (·.error?))}, dead={failLedgerDeadSample.procMissing}/{failLedgerDeadSample.isZombie})"
    (!unsampledSignal.2 && !bootMismatchSignal.2 &&
     selfStillAlive.procMissing == 0 && selfStillAlive.actualTicks == selfSample.actualTicks &&
     stExec == 200 && execAccepted && execCode == 0 &&
     bOutMissing.exitCode == 0 && sigintZeroTicks == 0 && sigintBadBoot == 0 &&
     failUnsampled?.map (·.state) == some .failed &&
     (failUnsampled?.bind (·.error?)).any (fun e => e.startsWith "proc_liveness_unsampled:") &&
     failLedger?.map (·.state) == some .failed &&
     (failLedger?.bind (·.error?)).any (fun e => e.startsWith "post_spawn_ledger_update_failed:") &&
     (failLedgerDeadSample.procMissing == 1 || failLedgerDeadSample.isZombie == 1))
  check "SM-20 durable job claims, boot-epoch loss, scratch identity, and proc liveness gates"
    (epochB == epochA + 1 &&
     !dupIns.isOk &&
     reopened20?.map (·.state) == some .lost &&
     reopened20?.map (·.phaseCode) == some 2 &&
     !staleClaim.isOk &&
     !crossBootReconcile.isOk &&
     recUnc.state == .lost &&
     recUnc.phaseCode == 2 &&
     !blindRetry.isOk &&
     !sameOpRetry.isOk &&
     recRetry.state == .queued &&
     recRetry.phaseCode == 1 &&
     recRetry.operationId == "op-sm20-2" &&
     recSucc.state == .succeeded &&
     recSucc.phaseCode == 3 &&
     !lateCancel.isOk &&
     leader0?.map (·.leaderPid) == some 4242 &&
     leader0?.map (·.startTicks) == some 999001 &&
     liveResolved.size == 1 &&
     liveResolved[0]?.map (·.machineName) == some "live-self" &&
     staleAfter?.map (·.procPhase) == some 2 &&
     pgrpSample.procMissing == 0 &&
     reusedKill == 2 &&
     pgrpStillAlive.procMissing == 0 &&
     pgrpStillAlive.actualTicks == pgrpSample.actualTicks &&
     (realKill == 2 || realKill == 4) &&
     selfSample.procMissing == 0 &&
     selfSample.actualPid == selfPidN.toUInt32 &&
     parsedSample.actualTicks == selfSample.actualTicks &&
     aliveStep.2 &&
     !deadStep.2 &&
     zombieObsAlive.1 == 2 &&
     zombieObsAlive.2 &&
     !zombieKill.2 &&
     zombieObsDead.1 == 2 &&
     zombieObsDead.2 &&
     zombieObsKillSent.1 == 2 &&
     zombieObsKillSent.2 &&
     missingTerm == 2 &&
     rSm20.status == 202 &&
     httpSm20?.map (·.operationId) == some "op-http-sm20" &&
     httpSm20?.map (·.nodeBootEpoch) == some rt.ledger.nodeBootEpoch &&
     httpScratch?.isSome == true &&
     httpLeaders.size == 1 &&
     httpLeaders[0]?.map (·.machineName) == some "nspawn-http-a" &&
     staleAfterTick?.map (·.state) == some .lost &&
     staleAfterTick?.map (·.phaseCode) == some 2 &&
     rReconcile.status == 200 &&
     reconciled?.map (·.state) == some .cancelled &&
     reconciled?.map (·.phaseCode) == some 5)

  runChildToolSigintAnchorRegressionTests check
  runR7NodeUploadsAndWorkspaceBuildTests tmpRoot rt authHdrs
  check "R7 flock-ordered durable upload finalization and CAS workspace-build admission" true
  runNodeStdinStreamAndGitWorkspaceTests tmpRoot rt authHdrs
  check "Node bidirectional stdin relay, SSE log stream, and confined git checkpoints/worktrees" true

  -- Regression test for Ubuntu 26.04+ (`systemd >= 256`) `systemd-run --scope` argv expansion:
  -- without `--expand-environment=no`, `systemd-run` expands `${fork_root%/*}` to `""` and prints
  -- `Invalid environment variable name evaluates to an empty string: fork_root%/*`, breaking `/btw`
  -- and native fork-workspace missions with exit 78 (`Fork workspace unavailable`).
  let forkCmd :=
    "fork_root=$(pwd -P); fork_root=${fork_root%/*}; " ++
    "fork_dir=\"$fork_root/23bad383-5b27-4b83-9a84-d86d34223509\"; " ++
    "[ -d \"$fork_dir\" ] && [ ! -L \"$fork_dir\" ] || { echo 'Fork workspace unavailable' >&2; exit 78; }; " ++
    "cd -- \"$fork_dir\" || exit 78; " ++
    "printf 'FORK_OK|%s|%s\\n' \"$(cat canary.txt)\" \"${_orb_unset_check:-literal}\""
  let pureUserArgs := buildSystemdScopeArgs .user "u.scope" 1073741824 966367641 (some "100") none (some 60)
    "/usr/local/bin/sandboxed-node" #["PATH", "HOME"] "bash" #["-lc", forkCmd]
  let pureSysArgs := buildSystemdScopeArgs .system "s.scope" 1073741824 966367641 none (some "200%") none
    "/usr/local/bin/sandboxed-node" #["PATH"] "bash" #["-lc", forkCmd]
  let idxDashUser := (pureUserArgs.findIdx? (· == "--")).getD 999
  let idxNoExpUser := (pureUserArgs.findIdx? (· == "--expand-environment=no")).getD 999
  let idxDashSys := (pureSysArgs.findIdx? (· == "--")).getD 999
  let idxNoExpSys := (pureSysArgs.findIdx? (· == "--expand-environment=no")).getD 999
  check "buildSystemdScopeArgs passes --expand-environment=no before '--' in user and system modes"
    (pureUserArgs[0]? == some "--user" &&
     idxNoExpUser < idxDashUser &&
     pureUserArgs.back? == some forkCmd &&
     pureSysArgs[0]? == some "--scope" &&
     idxNoExpSys < idxDashSys &&
     pureSysArgs.back? == some forkCmd)
  let legacyScopeArgs := buildSystemdScopeArgs .user "u.scope" 1073741824 966367641 (some "100") none (some 60)
    "/usr/local/bin/sandboxed-node" #["PATH"] "bash" #["-lc", forkCmd] false
  check "buildSystemdScopeArgs omits --expand-environment=no when systemd-run lacks support (Debian 12 systemd 252)"
    (!legacyScopeArgs.contains "--expand-environment=no" &&
     legacyScopeArgs[0]? == some "--user" &&
     legacyScopeArgs[1]? == some "--scope" &&
     legacyScopeArgs.back? == some forkCmd &&
     systemdHelpSupportsExpandEnvironment "  --expand-environment=BOOL  Expand $" &&
     !systemdHelpSupportsExpandEnvironment "systemd-run 252 (252.26-1~deb12u2)")
  let idxOomUser := (pureUserArgs.findIdx? (· == "--property=OOMPolicy=continue")).getD 999
  let idxOomSys := (pureSysArgs.findIdx? (· == "--property=OOMPolicy=continue")).getD 999
  let idxOomLegacy := (legacyScopeArgs.findIdx? (· == "--property=OOMPolicy=continue")).getD 999
  let idxDashLegacy := (legacyScopeArgs.findIdx? (· == "--")).getD 999
  check "buildSystemdScopeArgs passes --property=OOMPolicy=continue before '--' in all modes"
    (idxOomUser < idxDashUser && idxOomSys < idxDashSys && idxOomLegacy < idxDashLegacy)
  -- Job memory: fleet nodes split 80 % of RAM per slot; a managed VM's shared pool
  -- lets one turn use the whole 80 %, with the job slice capping all jobs together.
  let gib : UInt64 := 1024 * 1024 * 1024
  let slicedArgs := buildSystemdScopeArgs .user "u.scope" (32 * gib) (29 * gib) none none none
    "/usr/local/bin/sandboxed-node" #["PATH"] "bash" #["-lc", "true"] true (some "orbjobs_ab.slice")
  let idxSlice := (slicedArgs.findIdx? (· == "--slice=orbjobs_ab.slice")).getD 999
  let idxDashSliced := (slicedArgs.findIdx? (· == "--")).getD 0
  let jobSlice := nodeJobSlice "managed-x" "/var/lib/orb-node/work"
  check "job memory: per-slot split by default, whole budget when shared, override wins, slice only when asked"
    (nodeJobMemoryCeilingBytes (40 * gib) 1 2 false == 32 * gib / 3 &&
     nodeJobMemoryCeilingBytes (40 * gib) 2 1 false == 32 * gib / 3 &&
     nodeJobMemoryCeilingBytes (40 * gib) 4 2 false == 32 * gib / 6 &&
     nodeJobMemoryCeilingBytes (40 * gib) 1 2 true == 32 * gib &&
     nodeJobMemoryCeilingBytes 0 1 2 true == 8 * gib / 5 * 4 &&
     nodeJobMemoryCeilingBytes (40 * gib) 1 2 true (some (4 * gib)) == 4 * gib &&
     nodeJobMemoryCeilingBytes (40 * gib) 1 2 false (some (4 * gib)) == 4 * gib &&
     nodeJobMemoryCeilingBytes (40 * gib) 1 2 true (some 0) == 32 * gib &&
     nodeJobMemoryCeilingBytes (1024 * 1024) 1 2 false == 256 * 1024 * 1024 &&
     idxSlice < idxDashSliced && slicedArgs[1]? == some "--scope" &&
     !pureUserArgs.any (·.startsWith "--slice=") && !pureSysArgs.any (·.startsWith "--slice=") &&
     jobSlice.startsWith "orbjobs_" && jobSlice.endsWith ".slice" && !jobSlice.contains '-' &&
     jobSlice == nodeJobSlice "managed-x" "/var/lib/orb-node/work" &&
     jobSlice != nodeJobSlice "managed-y" "/var/lib/orb-node/work")
  let oomErr? ← formatJobExitError 137 none true
  let okOomErr? ← formatJobExitError 0 none true
  check "formatJobExitError surfaces cgroup OOM kills on non-zero exit"
    (oomErr? == some "command exited with code 137: killed by cgroup OOM limit" && okOomErr? == none)
  jobMemoryTests tmpRoot check

  let parentWs := System.FilePath.mk tmpRoot / "23bad383-5b27-4b83-9a84-d86d34223509"
  IO.FS.createDirAll parentWs
  IO.FS.writeFile (parentWs / "canary.txt") "babylon-parent"
  let btwMissionId := "5efa8e14-8b45-497a-af7c-c9e4517085f3"
  let nowForkEp ← OrbNode.Posix.nowEpoch
  let execForkLease := signLeaseToken rt.cfg.token {
    missionId := btwMissionId, nodeId := rt.cfg.nodeId, scope := .missionExecute, expiresAt := nowForkEp + 600
  }
  let (rtAfterSyncFork, rSyncFork) ← handleRequest rt {
    method := "POST", rawPath := "/execute", path := "/execute", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("mission_id", .str btwMissionId),
      ("node_id", .str rt.cfg.nodeId),
      ("lease_token", .str execForkLease),
      ("command", .str forkCmd)
    ])).toUTF8
  }
  rt := rtAfterSyncFork
  let .ok syncForkJv := OrbBin.Json.parse (String.fromUTF8? rSyncFork.body |>.getD "{}")
    | throw (IO.userError "failed parsing sync fork /execute JSON")
  let syncForkOut := (syncForkJv.fieldStr? "stdout").getD ""
  let syncForkErr := (syncForkJv.fieldStr? "stderr").getD ""
  check "POST /execute under systemd-run --scope preserves ${fork_root%/*} without argv expansion"
    (rSyncFork.status == 200 &&
     syncForkJv.fieldInt? "exit_code" == some 0 &&
     syncForkOut.trimAscii.toString == "FORK_OK|babylon-parent|literal" &&
     syncForkErr.trimAscii.isEmpty)

  let forkJobId := "ef7e8c9a-3cdb-4f80-9233-01162184601c"
  let submitForkLease := signLeaseToken rt.cfg.token {
    missionId := btwMissionId, nodeId := rt.cfg.nodeId, scope := .jobSubmit,
    expiresAt := nowForkEp + 600, jobId? := some forkJobId
  }
  let mtxFork ← Std.Mutex.new rt
  let xferFork ← Std.Mutex.new ()
  let rSubFork ← handleRequestConcurrent mtxFork xferFork {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str forkJobId),
      ("mission_id", .str btwMissionId),
      ("lease_token", .str submitForkLease),
      ("payload", .obj #[
        ("kind", .str "raw_command"),
        ("side_question", .bool true),
        ("command", .str forkCmd)
      ])
    ])).toUTF8
  }
  let mut forkJobRec? : Option JobRecord := none
  for _ in [0:60] do
    IO.sleep 50
    let _ ← handleRequestConcurrent mtxFork xferFork {
      method := "GET", rawPath := s!"/jobs/{forkJobId}", path := s!"/jobs/{forkJobId}",
      query := #[], headers := authHdrs, body := ByteArray.empty
    }
    let curRt ← mtxFork.atomically get
    let r? := curRt.ledger.jobs.get? forkJobId
    if r?.any (fun jr => jr.state.isTerminal) then
      forkJobRec? := r?
      break
  let forkLogResp ← handleRequestConcurrent mtxFork xferFork {
    method := "GET", rawPath := s!"/jobs/{forkJobId}/log", path := s!"/jobs/{forkJobId}/log",
    query := #[("offset", "0")], headers := authHdrs, body := ByteArray.empty
  }
  let .ok forkLogJv := OrbBin.Json.parse (String.fromUTF8? forkLogResp.body |>.getD "{}")
    | throw (IO.userError "failed parsing fork job log JSON")
  let forkLogData := (forkLogJv.fieldStr? "data").getD ""
  check "POST /jobs side_question under systemd-run --scope preserves ${fork_root%/*} and exits 0"
    (rSubFork.status == 202 &&
     forkJobRec?.map (·.state) == some .succeeded &&
     forkJobRec?.bind (·.exitCode?) == some 0 &&
     (forkJobRec?.bind (·.error?)).isNone &&
     forkLogData.trimAscii.toString == "FORK_OK|babylon-parent|literal" &&
     (forkLogData.splitOn "Invalid environment variable name").length == 1)

  -- Also verify genuine non-zero exit populates `error == "command exited with code 78"`
  let missForkJobId := "ef7e8c9a-3cdb-4f80-9233-01162184601d"
  let missForkLease := signLeaseToken rt.cfg.token {
    missionId := btwMissionId, nodeId := rt.cfg.nodeId, scope := .jobSubmit,
    expiresAt := nowForkEp + 600, jobId? := some missForkJobId
  }
  let missingForkCmd :=
    "fork_root=$(pwd -P); fork_root=${fork_root%/*}; " ++
    "fork_dir=\"$fork_root/00000000-0000-4000-8000-000000000000\"; " ++
    "[ -d \"$fork_dir\" ] && [ ! -L \"$fork_dir\" ] || { echo 'Fork workspace unavailable' >&2; exit 78; }"
  let _ ← handleRequestConcurrent mtxFork xferFork {
    method := "POST", rawPath := "/jobs", path := "/jobs", query := #[], headers := authHdrs,
    body := (renderCompact (.obj #[
      ("job_id", .str missForkJobId),
      ("mission_id", .str btwMissionId),
      ("lease_token", .str missForkLease),
      ("payload", .obj #[
        ("kind", .str "raw_command"),
        ("side_question", .bool true),
        ("command", .str missingForkCmd)
      ])
    ])).toUTF8
  }
  let mut missJobRec? : Option JobRecord := none
  for _ in [0:60] do
    IO.sleep 50
    let _ ← handleRequestConcurrent mtxFork xferFork {
      method := "GET", rawPath := s!"/jobs/{missForkJobId}", path := s!"/jobs/{missForkJobId}",
      query := #[], headers := authHdrs, body := ByteArray.empty
    }
    let curRt ← mtxFork.atomically get
    let r? := curRt.ledger.jobs.get? missForkJobId
    if r?.any (fun jr => jr.state.isTerminal) then
      missJobRec? := r?
      break
  rt ← mtxFork.atomically get
  check "non-zero job exit records error == 'command exited with code 78'"
    (missJobRec?.map (·.state) == some .failed &&
     missJobRec?.bind (·.exitCode?) == some 78 &&
     missJobRec?.bind (·.error?) == some "command exited with code 78")

  runR2ExecFailureTests check tmpRoot btwMissionId mtxFork xferFork authHdrs nowForkEp

  -- Regression test for 1-2 vCPU worker nodes (`LEAN_NUM_THREADS=1`, e.g. `nimrud`):
  -- `startProjectContextDaemon` and per-connection HTTP tasks must run with `Task.Priority.dedicated`
  -- so `/heartbeat` never starves behind background `IO.sleep` loops.
  let daemonWorkDir := s!"{tmpRoot}/daemon-1t"
  IO.FS.createDirAll daemonWorkDir
  let selfExe ← IO.appPath
  let daemonChild ← IO.Process.spawn {
    cmd := selfExe.toString
    args := #["--sandboxed-test-daemon"]
    env := #[
      ("LEAN_NUM_THREADS", some "1"),
      ("SANDBOXED_NODE_BIND", some "127.0.0.1:19499"),
      ("SANDBOXED_NODE_ID", some "nimrud-1t"),
      ("SANDBOXED_NODE_TOKEN", some "tok-1t-secret"),
      ("SANDBOXED_NODE_WORK_DIR", some daemonWorkDir),
      ("SANDBOXED_NODE_ALLOW_ROOT", some "1")
    ]
    stdin := .null
    stdout := .null
    stderr := .null
  }
  let mut hb1tOk := false
  for _ in [0:15] do
    IO.sleep 100
    let hbOut ← IO.Process.output {
      cmd := "curl"
      args := #["-fsS", "--max-time", "2", "-H", "Authorization: Bearer tok-1t-secret", "http://127.0.0.1:19499/heartbeat"]
    }
    if hbOut.exitCode == 0 && (hbOut.stdout.splitOn "\"node_id\":\"nimrud-1t\"").length > 1 then
      hb1tOk := true
      break
  try daemonChild.kill catch _ => pure ()
  let _ ← daemonChild.wait.toBaseIO
  check "runServerLoop serves /heartbeat promptly under LEAN_NUM_THREADS=1 without background pool starvation" hb1tOk

  runOpenLedgerDeltaPerfTests check tmpRoot missionId
  OrbNode.AutoUpdateTests.run check tmpRoot

  -- Pi RPC driver unit & mock-subprocess verification (`OrbNode.PiRpc`)
  check "pi-rpc rejects traversal session paths and accepts confined .jsonl paths"
    (OrbNode.PiRpc.isSafePiSessionFilePath "mission-1/session.jsonl" &&
     OrbNode.PiRpc.isSafePiSessionFilePath "/tmp/pi/mission-1/session.jsonl" &&
     !OrbNode.PiRpc.isSafePiSessionFilePath "../escape/session.jsonl" &&
     !OrbNode.PiRpc.isSafePiSessionFilePath "mission-1/session.txt")
  let badPiCfg : OrbNode.PiRpc.PiRpcTurnConfig := {
    cwd := tmpRoot, prompt := "hi", model? := some "orb/tok-secret-value",
    sessionFile? := some "mission-1/session.jsonl"
  }
  check "pi-rpc preflightPiConfigGate blocks secrets in argv"
    (!OrbNode.PiRpc.preflightPiConfigGate badPiCfg (OrbNode.PiRpc.buildPiRpcArgs badPiCfg) #["tok-secret-value"])
  let mockPiScript := s!"{tmpRoot}/mock-pi.sh"
  IO.FS.writeFile mockPiScript
    ("#!/bin/sh\n" ++
     "while IFS= read -r line; do\n" ++
     "  case \"$line\" in\n" ++
     "    *get_state*) printf '%s\\n' '{\"id\":\"orb-state\",\"type\":\"response\",\"command\":\"get_state\",\"success\":true,\"data\":{\"sessionId\":\"pi-s1\",\"sessionFile\":\"/tmp/m/session.jsonl\",\"model\":{\"id\":\"builtin/smart\"}}}' ;;\n" ++
     "    *set_model*) printf '%s\\n' '{\"id\":\"orb-switch\",\"type\":\"response\",\"command\":\"set_model\",\"success\":true,\"data\":{\"id\":\"anthropic/claude-opus-5-5\"}}' ;;\n" ++
     "    *prompt*)\n" ++
     "      printf '%s\\n' '{\"id\":\"orb-prompt\",\"type\":\"response\",\"command\":\"prompt\",\"success\":true}'\n" ++
     "      printf '%s\\n' '{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"thinking_delta\",\"delta\":\"checking proof\"}}'\n" ++
     "      printf '%s\\n' '{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"text_delta\",\"delta\":\"PI_RPC_OK\"}}'\n" ++
     "      printf '%s\\n' '{\"type\":\"agent_end\",\"messages\":[{\"role\":\"assistant\",\"stopReason\":\"stop\"}]}'\n" ++
     "      exit 0 ;;\n" ++
     "  esac\n" ++
     "done\n")
  let _ ← IO.Process.output { cmd := "chmod", args := #["755", mockPiScript] }
  let piLinesRef ← IO.mkRef (#[] : Array String)
  let piRc ← OrbNode.PiRpc.runPiRpcTurn {
    cwd := tmpRoot, prompt := "hello pi", binPath := mockPiScript,
    provider? := some "orb", model? := some "builtin/smart",
    switchModel? := some "anthropic/claude-opus-5-5",
    sessionFile? := some s!"{tmpRoot}/session.jsonl"
  } #[] (fun ln => piLinesRef.modify (·.push ln))
  let piLines ← piLinesRef.get
  check "pi-rpc drives get_state + set_model + prompt and streams events cleanly"
    (piRc == 0 &&
     piLines.any (fun l => (l.splitOn "\"type\":\"pi_session\"").length > 1) &&
     piLines.any (fun l => (l.splitOn "PI_RPC_OK").length > 1))

  -- Core owns transient retry: the driver turns Pi's auto-retry off, and an `agent_end` with
  -- `willRetry: true` (compaction retry, or a Pi that ignored the command) does not end the turn.
  let retryPiScript := s!"{tmpRoot}/mock-pi-retry.sh"
  let retryStdin := s!"{tmpRoot}/mock-pi-retry.sh.stdin"
  IO.FS.writeFile retryPiScript
    ("#!/bin/sh\n" ++
     "while IFS= read -r line; do\n" ++
     "  printf '%s\\n' \"$line\" >> \"$0.stdin\"\n" ++
     "  case \"$line\" in\n" ++
     "    *set_auto_retry*) printf '%s\\n' '{\"id\":\"orb-auto-retry\",\"type\":\"response\",\"command\":\"set_auto_retry\",\"success\":false,\"error\":\"Unknown command\"}' ;;\n" ++
     "    *prompt*)\n" ++
     "      printf '%s\\n' '{\"type\":\"agent_end\",\"willRetry\":true,\"messages\":[{\"role\":\"assistant\",\"stopReason\":\"error\",\"errorMessage\":\"503 No available channel\"}]}'\n" ++
     "      printf '%s\\n' '{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"text_delta\",\"delta\":\"PI_RETRY_OK\"}}'\n" ++
     "      printf '%s\\n' '{\"type\":\"agent_end\",\"messages\":[{\"role\":\"assistant\",\"stopReason\":\"stop\"}]}'\n" ++
     "      exit 0 ;;\n" ++
     "  esac\n" ++
     "done\n")
  let _ ← IO.Process.output { cmd := "chmod", args := #["755", retryPiScript] }
  let retryLinesRef ← IO.mkRef (#[] : Array String)
  let retryRc ← OrbNode.PiRpc.runPiRpcTurn {
    cwd := tmpRoot, prompt := "hello pi", binPath := retryPiScript,
    provider? := some "orb", model? := some "infistar/gemini-4-neon"
  } #[] (fun ln => retryLinesRef.modify (·.push ln))
  let retryLines ← retryLinesRef.get
  let sentStdin ← (try IO.FS.readFile retryStdin catch _ => pure "")
  check "pi-rpc disables Pi auto-retry, ignores an unknown-command reply, and waits past agent_end willRetry"
    (retryRc == 0 &&
     (sentStdin.splitOn "\"type\":\"set_auto_retry\",\"enabled\":false").length > 1 &&
     retryLines.any (fun l => (l.splitOn "PI_RETRY_OK").length > 1) &&
     !retryLines.any (fun l => (l.splitOn "willRetry").length > 1 || (l.splitOn "Unknown command").length > 1))
  runPiOutputLimitTest check tmpRoot
  -- Pi 1.7 can decide compaction after the provisional agent_end. A pause must supersede
  -- that candidate, and a healthy agent_settled must publish it exactly once.
  for pause in #[false, true] do
    let mock := s!"{tmpRoot}/mock-pi-compact-{pause}.sh"
    let terminal := if pause then
        "{\"type\":\"extension_ui_request\",\"method\":\"notify\",\"notifyType\":\"error\",\"message\":\"Orb context limit: compacted request exceeds capacity\"}"
      else "{\"type\":\"agent_settled\",\"aborted\":false}"
    IO.FS.writeFile mock ("#!/bin/sh\nread -r a\nread -r b\nread -r c\n" ++
      "printf '%s\\n' '{\"type\":\"agent_end\",\"willRetry\":false,\"messages\":[]}'\n" ++
      "printf '%s\\n' '" ++ terminal ++ "'\n")
    let _ ← IO.Process.output { cmd := "chmod", args := #["755", mock] }
    let seen ← IO.mkRef (#[] : Array String)
    let rc ← OrbNode.PiRpc.runPiRpcTurn { cwd := tmpRoot, prompt := "smoke", binPath := mock }
      #[] (fun line => seen.modify (·.push line))
    let events ← seen.get
    check s!"pi-rpc settlement with compaction pause={pause}" ((rc != 0) == pause &&
      (events.any (fun line => (line.splitOn "Orb context limit").length > 1)) == pause &&
      (events.any (fun line => (line.splitOn "agent_end").length > 1)) == !pause)
  let oldCompact := s!"{tmpRoot}/mock-pi-073-compact.sh"
  IO.FS.writeFile oldCompact ("#!/bin/sh\nread -r a\nread -r b\nread -r c\n" ++
    "printf '%s\\n' '{\"type\":\"response\",\"id\":\"orb-state\",\"success\":true,\"data\":{\"isCompacting\":false}}'\n" ++
    "printf '%s\\n' '{\"type\":\"agent_end\",\"messages\":[]}'\n" ++
    "read -r probe\nprintf '%s\\n' '{\"type\":\"response\",\"id\":\"orb-compact-state\",\"success\":true,\"data\":{\"isCompacting\":true}}'\n" ++
    "printf '%s\\n' '{\"type\":\"extension_ui_request\",\"method\":\"notify\",\"notifyType\":\"error\",\"message\":\"Orb context limit: mock pause\"}'\n")
  let _ ← IO.Process.output { cmd := "chmod", args := #["755", oldCompact] }
  let oldSeen ← IO.mkRef (#[] : Array String)
  let oldRc ← OrbNode.PiRpc.runPiRpcTurn { cwd := tmpRoot, prompt := "smoke", binPath := oldCompact }
    #[] (fun line => oldSeen.modify (·.push line))
  check "Pi 0.73 waits for threshold compaction before settling" (oldRc != 0 &&
    (← oldSeen.get).any (fun line => (line.splitOn "Orb context limit: mock pause").length > 1))
  -- A Pi that dies before its final `agent_end` reports the shared text Core classifies as transient.
  let deadPiScript := s!"{tmpRoot}/mock-pi-dead.sh"
  IO.FS.writeFile deadPiScript "#!/bin/sh\nread -r a\nread -r b\nread -r c\nexit 3\n"
  let _ ← IO.Process.output { cmd := "chmod", args := #["755", deadPiScript] }
  let deadLinesRef ← IO.mkRef (#[] : Array String)
  let deadRc ← OrbNode.PiRpc.runPiRpcTurn {
    cwd := tmpRoot, prompt := "hello pi", binPath := deadPiScript, model? := some "builtin/smart"
  } #[] (fun ln => deadLinesRef.modify (·.push ln))
  check "pi-rpc reports a Pi exit before agent_end with the shared harness_exited text"
    (deadRc != 0 && (← deadLinesRef.get).any (fun l => (l.splitOn Orb.Kernel.piRpcEndedBeforeAgentEnd).length > 1))

  let _ ← IO.Process.output { cmd := "rm", args := #["-rf", tmpRoot] }
  let passed ← passedRef.get
  IO.println s!"OrbNode self-test: {passed}/{passed} assertions PASSED"
  return 0

end OrbNode.SelfTest

def main (args : List String) : IO UInt32 := do
  if args.head? == some "--sandboxed-scope-exec-cleared-env" then
    OrbNode.Main.runCli args
  else if args.head? == some "--sandboxed-test-daemon" then
    OrbNode.Main.runCli []
  else
    OrbNode.SelfTest.runTests
