/-
  OrbNode.AutoUpdateTests: Unit & live HTTP self-tests for Core-driven idle auto-update,
  `.prev` backup + atomic swap, automatic crash/timeout rollback & quarantine, and
  declarative harness CLI bundle resync.
-/
import LeanSys.Auth
import OrbBin.Json
import OrbBin.PosixExt
import OrbNode.Posix
import OrbNode.AutoUpdate

namespace OrbNode.AutoUpdateTests

open LeanSys.Auth
open OrbBin.Json
open OrbBin.PosixExt
open OrbNode.AutoUpdate

private def mkDummyElf64 (arch : String) (payload : String) : ByteArray :=
  let header : Array UInt8 := #[
    0x7f, 0x45, 0x4c, 0x46, 0x02, 0x01, 0x01, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x02, 0x00,
    if arch == "aarch64" then 0xb7 else 0x3e, 0x00
  ]
  ByteArray.mk header ++ payload.toUTF8

private def readAllReq (cfd : UInt32) : IO String := do
  let mut acc := ByteArray.empty
  for _ in [0:20] do
    let chunk ← OrbNode.Posix.fdRead cfd 65536
    if chunk.isEmpty then break
    acc := acc ++ chunk
    let s := (String.fromUTF8? acc).getD ""
    if (s.splitOn "\r\n\r\n").length > 1 then
      let parts := s.splitOn "\r\n\r\n"
      let hdr := parts[0]!
      let bodyStr := String.intercalate "\r\n\r\n" parts.tail!
      let cl :=
        ((hdr.splitOn "\r\n").findSome? fun ln =>
          let low := ln.toLower
          if low.startsWith "content-length:" then (low.drop 15).trimAscii.toString.toNat? else none).getD 0
      if bodyStr.toUTF8.size >= cl then break
  return (String.fromUTF8? acc).getD ""

private def writeHttpResp (cfd : UInt32) (status : Nat) (ctype : String) (body : ByteArray) : IO Unit := do
  let hdr := s!"HTTP/1.1 {status} OK\r\nContent-Type: {ctype}\r\nContent-Length: {body.size}\r\nConnection: close\r\n\r\n"
  let _ ← OrbNode.Posix.fdWriteAll cfd (hdr.toUTF8 ++ body)

private def writeHttpRedirect (cfd : UInt32) (location : String) : IO Unit := do
  let hdr := s!"HTTP/1.1 302 Found\r\nLocation: {location}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
  let _ ← OrbNode.Posix.fdWriteAll cfd hdr.toUTF8

private def writeHttpChunkedResp (cfd : UInt32) (ctype : String) (chunks : Array ByteArray) : IO Unit := do
  let hdr := s!"HTTP/1.1 200 OK\r\nContent-Type: {ctype}\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
  let _ ← OrbNode.Posix.fdWriteAll cfd hdr.toUTF8
  for c in chunks do
    if !c.isEmpty then
      let hexLen := String.ofList (Nat.toDigits 16 c.size)
      let _ ← OrbNode.Posix.fdWriteAll cfd (s!"{hexLen}\r\n".toUTF8 ++ c ++ "\r\n".toUTF8)
  let _ ← OrbNode.Posix.fdWriteAll cfd "0\r\n\r\n".toUTF8

def testCodexCandidate (check : String → Bool → IO Unit) (tmpRoot : String)
    (checkPreparation : String → System.FilePath → System.FilePath → System.FilePath → IO Unit) : IO Unit := do
  let root := tmpRoot ++ "/.candidate-test/codex install's fixture"
  let tools := root ++ "/tools"
  let bin := tools ++ "/bin"
  let archive := root ++ "/candidate.tgz"
  let exe := root ++ "/package/bin/codex"
  let writeHost (vendor : System.FilePath) : IO Unit := do
    let host := vendor / "bin" / "codex-code-mode-host"
    IO.FS.writeFile host "#!/bin/sh\nexit 0\n"
    let _ ← chmod host.toString 0o755
  let package := System.FilePath.mk root / "package"
  let python := (← IO.Process.run { cmd := "python3", args := #["-I", "-c", "import sys; print(sys.executable)"] }).trimAscii.toString
  IO.FS.createDirAll (root ++ "/package/bin")
  IO.FS.createDirAll (root ++ "/tools-real")
  let _ ← IO.Process.run { cmd := "ln", args := #["-s", "tools-real", tools] }
  -- Emulate the nonce contract of the real loopback probe. All candidates
  -- advertise the same version. The mutating candidate even passes the probe.
  let candidate (tag : String) (publicOpt : System.FilePath) (sharedOnly : Bool) : IO (Except String Unit) := do
    writeHost package
    if tag == "missing-host" then IO.FS.removeFile (package / "bin" / "codex-code-mode-host")
    IO.FS.writeFile exe (s!"#!{python} -I\ntag = '{tag}'\n" ++ r#"
import json, sys, urllib.request, urllib.error
if sys.argv[1] == '--version':
    print('1.2.3')
    sys.exit(0)
if sys.argv[1] == 'identity':
    print(tag)
    sys.exit(0)
if tag == 'mutating-host':
    with open(__file__ + '-code-mode-host', 'a') as f:
        f.write('# changed during probe')
if tag == 'broken':
    sys.exit(132)
if tag == 'mutating':
    with open(__file__, 'a') as f:
        f.write('# changed during probe')
url = next(x.split('=', 1)[1].strip('"') for x in sys.argv if '.base_url=' in x)
body = dict(model=sys.argv[sys.argv.index('-m') + 1])
if tag == 'wrong-model':
    body['model'] = 'other'
def turn():
    with urllib.request.urlopen(url + '/responses', data=json.dumps(body).encode(), timeout=5) as res:
        events = [json.loads(line[6:]) for line in res if line.startswith(b'data: ')]
        return events[-1]['response']['output'][0]['content'][0]['text']
try:
    text = turn()
except urllib.error.HTTPError as e:
    print(e.read())
    sys.exit(1)
if tag == 'repeat':
    turn()
print(json.dumps(dict(type='turn.started')))
print(json.dumps(dict(type='item.completed', item=dict(type='agent_message', text='wrong' if tag == 'wrong' else text))))
if tag != 'unfinished':
    print(json.dumps(dict(type='turn.completed')))
if tag == 'late-crash':
    sys.exit(132)
"#)
    let _ ← chmod exe 0o755
    let _ ← IO.Process.run { cmd := "tar", args := #["-czf", archive, "-C", root, "package"] }
    let some digest ← sha256FileFast archive | throw (IO.userError "fixture hash failed")
    installDownloadedHarnessFromFile tools bin {
      name := "codex", bin := "codex", version := "1.2.3", format := "codex-npm-tgz", sha256 := digest
    } archive publicOpt sharedOnly
  let install (tag : String) := candidate tag (System.FilePath.mk root / "empty-opt") true
  let installFleet (tag : String) (opt : System.FilePath) := candidate tag opt false
  let identity (suffix : String) : IO String := do
    return (← IO.Process.run { cmd := bin ++ "/codex" ++ suffix, args := #["identity"] }).trimAscii.toString
  let absentPublic := System.FilePath.mk root / "absent-public"
  let unpaired ← installFleet "first" absentPublic
  check "a missing public install cannot switch an unmarked confined node to a private-only launcher"
    (!unpaired.isOk && !(← (System.FilePath.mk bin / "codex").pathExists) &&
      !(← (System.FilePath.mk tools / "codex").pathExists) &&
      ((← bindCodexLauncher root codexLauncherPrelude true true absentPublic).toOption == some codexLauncherPrelude))
  if unpaired.isOk then throw (IO.userError "unpaired private promotion")
  let emptyStage := System.FilePath.mk root / "empty-stage"
  IO.FS.createDirAll (emptyStage / "orb" / "codex")
  check "empty managed public root stays closed without creating a private candidate"
    (!(← bindCodexLauncher root codexLauncherPrelude true true emptyStage).isOk &&
      !(← installFleet "first" emptyStage).isOk && !(← (System.FilePath.mk tools / "codex").pathExists))
  let damaged := System.FilePath.mk root / "broken-public"
  IO.FS.createDirAll (damaged / "orb" / "bin")
  for path in #[damaged / "orb" / "bin" / "codex", damaged / "orb" / "codex"] do
    let _ ← IO.Process.run {cmd := "ln", args := #["-s", "missing", path.toString]}
    let result ← installFleet "first" damaged
    check "dangling public paths cannot be mistaken for an unmanaged installation"
      ((match result with | .error e => e.contains "cannot inspect public" | _ => false) &&
        !(← bindCodexLauncher root codexLauncherPrelude true true damaged).isOk &&
        !(← (System.FilePath.mk tools / "codex").pathExists))
    IO.FS.removeFile path
  check "first Codex candidate promoted" (← install "first").isOk
  -- The very first promotion has no rollback launcher. Losing the active
  -- wrapper must not reclassify this node as unmanaged on either job lane.
  let launcher := System.FilePath.mk bin / "codex"
  let held := System.FilePath.mk bin / "held"
  let privateOpt := System.FilePath.mk root / "no-public-installation"
  IO.FS.rename launcher held
  try
    check "missing first launcher prevents shared and confined PATH fallback"
      (!(← bindCodexLauncher root codexLauncherPrelude true false privateOpt).isOk &&
       !(← bindCodexLauncher root codexLauncherPrelude true true privateOpt).isOk)
    check "missing first launcher triggers drift" (!(← codexInstallationIntact root))
  finally
    IO.FS.rename held launcher
  let #[initial] := (← (System.FilePath.mk tools / "codex").readDir)
    | throw (IO.userError "expected one generation")
  IO.FS.removeFile (initial.path / "bin" / "codex")
  check "first repair keeps old helpers until a later boot even without a backup"
    ((← install "first").isOk && (← initial.path.pathExists))
  let shadow := root ++ "/shadow"
  IO.FS.createDirAll shadow
  IO.FS.writeFile (shadow ++ "/codex") "#!/bin/sh\necho shadow\n"
  let _ ← chmod (shadow ++ "/codex") 0o755
  let command := codexLauncherPrelude ++ "command -v \"$orb_codex_launcher\" >/dev/null && \"$orb_codex_launcher\" identity"
  let .ok bound ← bindCodexLauncher root command true | throw (IO.userError "Codex binding failed")
  let runShell (cmd : String) : IO String := do
    let body := "PATH=" ++ shellSingleQuote shadow ++ ":\"$PATH\"; " ++ cmd
    return (← IO.Process.run {cmd := "bash", args := #["-lc", body]}).trimAscii.toString
  check "managed command wins even after login PATH reset"
    ((← runShell command) == "shadow" && (← runShell bound) == "first")
  let .ok raw ← bindCodexLauncher root command false | throw (IO.userError "raw binding")
  let opt := System.FilePath.mk root / "opt"
  IO.FS.createDirAll (root ++ "/other/tools/codex")
  let .ok absent ← bindCodexLauncher (root ++ "/other") command true false opt
    | throw (IO.userError "unmanaged binding")
  check "unmarked and unmanaged jobs unchanged" (raw == command && absent == command)
  check "marked malformed command rejected" (!(← bindCodexLauncher root "echo codex" true).isOk)
  check "confined cannot fall through to a shadow without provisioned binary"
    (!(← bindCodexLauncher root command true true opt).isOk)
  let publicBin := opt / "orb" / "bin"
  let vendor := opt / "sandboxed-tools" / "codex" / "1.2.3" / "vendor" / "x86_64-unknown-linux-musl"
  IO.FS.createDirAll publicBin
  IO.FS.createDirAll (vendor / "bin")
  writeHost vendor
  let publicExe := vendor / "bin" / "codex"
  IO.FS.writeFile (publicBin / "codex") s!"#!/bin/sh\nV={vendor}\n"
  IO.FS.writeBinFile publicExe (← IO.FS.readBinFile exe)
  let _ ← chmod publicExe.toString 0o755
  let .ok confined ← bindCodexLauncher root command true true opt
    | throw (IO.userError "matching confined Codex binding")
  check "confined binds public copy by digest even with shadow PATH"
    (confined.contains (shellSingleQuote publicExe.toString) && (← runShell confined) == "first")
  let generations ← (System.FilePath.mk tools / "codex").readDir
  let #[active] := generations.filter (fun d => d.fileName.startsWith ".candidate-" && d.path != initial.path)
    | throw (IO.userError "expected one repaired generation")
  checkPreparation root opt (active.path / "bin" / "codex") publicExe
  let prior ← IO.FS.readBinFile exe
  let activeText ← IO.FS.readFile launcher
  check "losing all public paths blocks promotion without replacing the private launcher"
    (!(← installFleet "unstaged" absentPublic).isOk && (← IO.FS.readFile launcher) == activeText &&
      (← identity "") == "first")
  check "legacy public installation gates an unmatched private update"
    (!(← installFleet "unstaged" opt).isOk && (← identity "") == "first" &&
      (← bindCodexLauncher root command true true opt).isOk)
  let retryTools := root ++ "/retry/tools"
  let some retrySha ← sha256FileFast archive | throw (IO.userError "missing retry archive")
  let retry := installDownloadedHarnessFromFile retryTools (retryTools ++ "/bin") {
    name := "codex", bin := "codex", version := "1.2.3", format := "codex-npm-tgz", sha256 := retrySha
  } archive opt
  check "same archive waits for matching public bytes before another candidate"
    (!(← retry).isOk && !(← (System.FilePath.mk retryTools / "codex").pathExists))
  IO.FS.writeBinFile publicExe (← IO.FS.readBinFile exe)
  check "matching legacy pair immediately releases the deferred archive" (← retry).isOk
  IO.FS.writeBinFile publicExe prior
  IO.FS.writeBinFile exe prior
  IO.FS.rename (publicBin / "codex") (publicBin / "codex.prev")
  IO.FS.writeFile (publicBin / "codex") "#!/bin/sh\nV=/unrelated\n"
  check "an old matched public wrapper still binds during migration"
    ((← bindCodexLauncher root command true true opt).isOk)
  IO.FS.rename (publicBin / "codex.prev") (publicBin / "codex")
  IO.FS.writeFile publicExe "#!/bin/sh\necho 1.2.3\n"
  check "confined rejects same version with different bytes"
    (!(← bindCodexLauncher root command true true opt).isOk)
  let some digest ← codexPairDigest? package | throw (IO.userError "missing executable")
  let staged := opt / "orb" / "codex" / digest
  IO.FS.createDirAll (staged / "bin")
  writeHost staged
  let stagedExe := staged / "bin" / "codex"
  IO.FS.writeBinFile stagedExe (← IO.FS.readBinFile exe)
  let _ ← chmod stagedExe.toString 0o755
  check "staged public bytes alone are not approval"
    (!(← bindCodexLauncher root command true true opt).isOk && !(← installFleet "first" opt).isOk)
  IO.FS.writeFile (staged / ".orb-probe") s!"orb-codex-probe-v2 {digest}\n"
  let .ok pinned ← bindCodexLauncher root command true true opt
    | throw (IO.userError "staged generation not recognized")
  check "matching public generation works before pointer switch"
    ((← runShell pinned) == "first" && !(← installFleet "unmatched" opt).isOk && (← identity "") == "first")
  IO.FS.writeFile (publicBin / "codex") s!"#!/bin/sh\nV={staged}\n"
  let .ok publicOnly ← bindCodexLauncher (root ++ "/other") command true true opt
    | throw (IO.userError "public-only generation missing")
  check "public-only launch checks tested generation" ((← runShell publicOnly) == "first")
  -- Public activation can lead the private rollout. The private previous
  -- generation still resolves its own tested bytes, even after rollback.
  let some newerDigest ← codexPairDigest? package | throw (IO.userError "missing newer fixture")
  let newer := opt / "orb" / "codex" / newerDigest
  IO.FS.createDirAll (newer / "bin")
  writeHost newer
  IO.FS.writeBinFile (newer / "bin" / "codex") (← IO.FS.readBinFile exe)
  let _ ← chmod (newer / "bin" / "codex").toString 0o755
  IO.FS.writeFile (newer / ".orb-probe") s!"orb-codex-probe-v2 {newerDigest}\n"
  IO.FS.writeFile (publicBin / "codex.prev") s!"#!/bin/sh\nV={staged}\n"
  IO.FS.writeFile (publicBin / "codex") s!"#!/bin/sh\nV={newer}\n"
  let .ok previous ← bindCodexLauncher root command true true opt
    | throw (IO.userError "matching previous public generation missing")
  let .ok latest ← bindCodexLauncher (root ++ "/other") command true true opt
    | throw (IO.userError "newer public generation missing")
  IO.FS.rename launcher held
  try
    check "missing private launcher cannot select a different approved public default"
      (!(← bindCodexLauncher root command true true opt).isOk)
  finally
    IO.FS.rename held launcher
  check "confined rollback ignores a newer public default"
    ((← runShell previous) == "first" && (← runShell latest) == "unmatched")
  IO.FS.writeFile (publicBin / "codex") s!"#!/bin/sh\nV={staged}\n"
  let helper := staged / "bin" / "codex-code-mode-host"
  IO.FS.removeFile helper
  check "missing approved helper prevents public and confined launches"
    (!(← bindCodexLauncher root command true true opt).isOk &&
      !(← bindCodexLauncher (root ++ "/other") command true true opt).isOk)
  writeHost staged
  IO.FS.writeFile helper "#!/bin/sh\nexit 1\n"
  check "changed approved helper blocks a matching main executable"
    (!(← bindCodexLauncher root command true true opt).isOk)
  writeHost staged
  IO.FS.writeFile stagedExe "changed"
  check "changed public generation fails closed"
    (!(← bindCodexLauncher root command true true opt).isOk &&
      !(← bindCodexLauncher (root ++ "/other") command true true opt).isOk)
  let original ← IO.FS.readFile (bin ++ "/codex")
  let absentOpt := System.FilePath.mk root / "absent-opt"
  let legacy := root ++ "/legacy"
  let legacyBin := System.FilePath.mk (managedToolsBinDir legacy)
  IO.FS.createDirAll legacyBin
  let path := legacyBin / "codex"
  let _ ← IO.Process.run {cmd := "ln", args := #["-s", "missing", path.toString]}
  check "dangling launcher refuses without throwing"
    (match ← (bindCodexLauncher legacy command true false absentOpt).toBaseIO with
     | .ok (.error _) => true
     | _ => false)
  IO.FS.removeFile path
  let old := "#!/bin/sh\nV=/opt/sandboxed-tools/codex/1.2.3/vendor/x86_64-unknown-linux-musl\n" ++
    "PATH=\"$V/codex-path:$PATH\" CODEX_MANAGED_BY_NPM=1 exec \"$V/bin/codex\" \"$@\"\n"
  IO.FS.writeFile path old
  check "legacy local launcher is never bound inside private state for confined users"
    ((← bindCodexLauncher legacy command true false absentOpt).isOk &&
      !(← bindCodexLauncher legacy command true true absentOpt).isOk)
  for damaged in #[original.replace "# tested-sha256" "# damaged", original ++ String.ofList (List.replicate 8193 'x')] do
    IO.FS.writeFile (bin ++ "/codex") damaged
    check "damaged or oversized managed wrappers cannot enter legacy mode"
      (!(← bindCodexLauncher root command true false opt).isOk &&
       !(← bindCodexLauncher root command true true opt).isOk)
  IO.FS.writeFile (bin ++ "/codex") original
  let [mainDigest, _] := digest.splitOn "-" | throw (IO.userError "missing pair receipt")
  IO.FS.writeFile (bin ++ "/codex") (original.replace digest mainDigest)
  check "single-digest private receipt needs restaging" (!(← codexInstallationIntact root))
  IO.FS.writeFile (bin ++ "/codex") (original.replace "# generation " "# broken ")
  check "invalid launcher metadata never downgrades to legacy"
    (!(← bindCodexLauncher root command true).isOk)
  IO.FS.writeFile (bin ++ "/codex") original
  let lock ← IO.FS.Handle.mk (bin ++ "/codex.install.lock") .append
  lock.lock
  try
    check "concurrent promotion refused" (!(← install "busy").isOk && (← identity "") == "first")
  finally
    lock.unlock
  for tag in #["broken", "mutating", "missing-host", "mutating-host", "wrong-model", "wrong", "repeat", "unfinished", "late-crash"] do
    let result ← install tag
    check s!"same-version {tag} rejected with previous executable intact"
      (!result.isOk && (← IO.FS.readFile (bin ++ "/codex")) == original && (← identity "") == "first")
  IO.FS.createDir (bin ++ "/codex.prev")
  check "backup failure keeps original launcher" (!(← install "blocked").isOk && (← identity "") == "first")
  IO.FS.removeDir (bin ++ "/codex.prev")
  check "same-version valid candidate promoted" (← install "next").isOk
  check "prepared command remains on tested generation" ((← runShell bound) == "first")
  check "previous launcher still executes original bytes" ((← identity "") == "next" && (← identity ".prev") == "first")

  check "third valid candidate promoted" (← install "third").isOk
  let parent := System.FilePath.mk tools / "codex"
  let entries ← parent.readDir
  check "an admitted job can still use its helper path after two promotions"
    ((← runShell bound) == "first" &&
      (← identity "") == "third" && (← identity ".prev") == "next")
  let some retired := entries.find? (fun e =>
      match e.fileName.splitOn "." with
      | ["", "retired", id, _] => original.contains (".candidate-" ++ id)
      | _ => false)
    | check "first generation marked for retirement" false; return
  let [_, _, id, boot] := retired.fileName.splitOn "."
    | check "retirement marker format" false; return
  let oldBoot ← newUuidV4
  let first := parent / (".candidate-" ++ id)
  check "retired generation still present" ((← first.pathExists) && oldBoot != boot)
  -- A marker from another boot permits collection. No marker means an
  -- installer may still be probing that generation outside the lock.
  IO.FS.rename retired.path (parent / s!".retired.{id}.{oldBoot}")
  -- Even an old marker cannot authorize deleting the new rollback.
  let third ← IO.FS.readFile (bin ++ "/codex")
  let some active := entries.find? (fun e => third.contains e.fileName)
    | check "find third generation" false; return
  let ["", thirdId] := active.fileName.splitOn ".candidate-"
    | check "third generation format" false; return
  IO.FS.createDir (parent / s!".retired.{thirdId}.{oldBoot}")
  let pending := parent / (".candidate-" ++ (← newUuidV4))
  IO.FS.createDir pending
  check "later boot collects only the explicitly retired generation"
    ((← install "fourth").isOk && !(← first.pathExists) && (← pending.pathExists) &&
      (← identity "") == "fourth" && (← identity ".prev") == "third")

  let entries ← parent.readDir
  let active ← IO.FS.readFile (bin ++ "/codex")
  let some current := entries.find? (fun entry => active.contains entry.fileName)
    | throw (IO.userError "missing active generation")
  IO.FS.removeFile (current.path / "bin" / "codex")
  let pruned ← pruneBrokenManagedWrapper launcher "codex"
  let missing ← IO.Process.output { cmd := launcher.toString, args := #["--version"] }
  check "missing executable cannot launch" (!(← bindCodexLauncher root command true).isOk)
  check "missing tested target fails closed without pruning the launcher" (!pruned && missing.exitCode == 127)
  check "repair missing target without losing working rollback"
    ((← install "repair").isOk && (← identity "") == "repair" && (← identity ".prev") == "third")

  for tag in #["changed", "directory", "missing-host", "changed-host"] do
    let repaired ← IO.FS.readFile (bin ++ "/codex")
    let some repairedEntry := (← (System.FilePath.mk tools / "codex").readDir).find?
        (fun entry => repaired.contains entry.fileName)
      | throw (IO.userError "missing repaired generation")
    let target := repairedEntry.path / "bin" / (if tag.endsWith "-host" then "codex-code-mode-host" else "codex")
    if tag.startsWith "changed" then IO.FS.writeFile target "changed" else
      IO.FS.removeFile target
      if tag == "directory" then IO.FS.createDir target
    check s!"{tag} triggers fresh drift despite same version" (!(← codexInstallationIntact root))
    check s!"{tag} executable cannot launch" (!(← bindCodexLauncher root command true).isOk)
    check s!"{tag} target never replaces known rollback"
      ((← install "restored").isOk && (← identity "") == "restored" && (← identity ".prev") == "third")

  let rollback ← IO.FS.readFile (bin ++ "/codex.prev")
  let activeText ← IO.FS.readFile (bin ++ "/codex")
  IO.FS.writeFile (bin ++ "/codex") (activeText ++ "exit 1\n")
  check "unexpected launcher instructions refuse admission"
    (!(← bindCodexLauncher root command true).isOk)
  check "repairing invalid metadata retains the known rollback"
    ((← install "metadata-repair").isOk && (← IO.FS.readFile (bin ++ "/codex.prev")) == rollback)

def run (check : String → Bool → IO Unit) (tmpRoot : String) : IO Unit := do
  let shaA := bytesToHexLower (sha256Bytes "binary-A".toUTF8)
  let shaB := bytesToHexLower (sha256Bytes "binary-B".toUTF8)
  let emptySt : AutoUpdateState := {}

  -- 1. Pure eligibility gate checks
  check "auto-update gate admits idle uncordoned node with different target sha256"
    (shouldApplyBinaryUpdate true 0 0 false shaA shaB emptySt)
  check "auto-update gate blocks when running_jobs > 0"
    (!shouldApplyBinaryUpdate true 1 0 false shaA shaB emptySt)
  check "auto-update gate blocks when queued_jobs > 0"
    (!shouldApplyBinaryUpdate true 0 1 false shaA shaB emptySt)
  check "auto-update gate blocks when cordoned"
    (!shouldApplyBinaryUpdate true 0 0 true shaA shaB emptySt)
  check "auto-update gate no-ops when current_sha256 == target_sha256"
    (!shouldApplyBinaryUpdate true 0 0 false shaA shaA emptySt)
  check "auto-update gate blocks quarantined target sha256"
    (!shouldApplyBinaryUpdate true 0 0 false shaA shaB { emptySt with quarantinedSha256? := some shaB })
  check "auto-update gate allows new target sha256 after different sha was quarantined"
    (shouldApplyBinaryUpdate true 0 0 false shaA shaB { emptySt with quarantinedSha256? := some shaA })

  -- 2. Pure startup rollback window & crash detection
  let pendingSample : PendingUpdate := {
    targetSha256 := shaB
    prevSha256 := shaA
    binaryPath := "/tmp/bin"
    prevBinaryPath := "/tmp/bin.prev"
    startedAt := 1000
    startupWindowSecs := 90
    bootAttempts := 1
  }
  check "startup rollback detects crash before first heartbeat (bootAttempts >= 1)"
    (shouldRollbackStartup pendingSample 1010 false true == some "startup_crash_before_heartbeat")
  check "startup rollback detects first-heartbeat timeout after startup window"
    (shouldRollbackStartup { pendingSample with bootAttempts := 0 } 1090 false false == some "startup_heartbeat_timeout")
  check "startup rollback stays quiet inside startup window"
    (shouldRollbackStartup { pendingSample with bootAttempts := 0 } 1050 false false == none)
  check "startup rollback never triggers once first heartbeat confirmed"
    (shouldRollbackStartup pendingSample 2000 true true == none)

  -- 3. ELF arch validator
  let elfX64 := mkDummyElf64 "x86_64" "v2-node-payload"
  let elfArm := mkDummyElf64 "aarch64" "v2-arm-payload"
  check "verifyLinuxElfArch accepts x86_64 ELF for x86_64 and rejects aarch64"
    (verifyLinuxElfArch elfX64 "x86_64" && !verifyLinuxElfArch elfArm "x86_64" && verifyLinuxElfArch elfArm "aarch64")

  check "release versions match normalized tokens, never substrings"
    (cliVersionMatches "codex-cli v0.177.3" "0.177.3" &&
     !cliVersionMatches "0.177.30" "0.177.3" && !cliVersionMatches "0.177.3-rc1" "0.177.3")
  let recovered : AutoUpdateState := {
    lastRollbackReason? := some "startup_crash_before_heartbeat"
    lastRollbackAt? := some 10
    lastUpdateAt? := some 20
  }
  check "confirmed update supersedes previous rollback without losing its history"
    (recovered.toJson.fieldStr? "status" == some "idle" &&
     recovered.toJson.fieldStr? "rollback_reason" == recovered.lastRollbackReason? &&
     ({ recovered with lastRollbackAt? := some 30 } : AutoUpdateState).toJson.fieldStr? "status" == some "rolled_back")

  -- 4. CLI drift detection
  let cliManifest : CliBundleManifest := {
    profile := "default"
    version := "bundle-v1"
    harnesses := #[
      { name := "claude", bin := "claude", version := "2.1.322" },
      { name := "opencode", bin := "opencode", version := "1.19.3" },
      { name := "agy", bin := "agy", version := "1.5.0" }
    ]
  }
  let drifted := findDriftedCliHarnesses cliManifest #[
    ("claude", "2.1.322 (Claude Code)"),
    ("opencode", "1.18.0"),
    ("agy", "")
  ]
  check "findDriftedCliHarnesses detects missing and drifted CLIs while matching semver"
    (drifted.size == 2 && drifted.any (·.name == "opencode") && drifted.any (·.name == "agy"))

  -- 5. Live mock Core test: download, sha256 verification, atomic swap keeping .prev,
  --    heartbeat confirmation, crash/timeout rollback + quarantine + rollback report, and CLI resync!
  let testDir := s!"{tmpRoot}/auto-update-e2e"
  let stateDir := s!"{testDir}/state"
  let binPath := s!"{testDir}/bin/sandboxed-node"
  IO.FS.createDirAll s!"{testDir}/bin"
  IO.FS.createDirAll stateDir
  let hostArch ← detectHostArch
  let oldBinBytes := mkDummyElf64 hostArch "v1-old-sandboxed-node"
  -- Exercise the startup preflight with a small native ELF.
  let newBinBytes ← if hostArch == "x86_64" && !System.Platform.isOSX then
    IO.FS.readBinFile "/bin/true"
  else pure (mkDummyElf64 hostArch "v2-new-sandboxed-node")
  let oldSha := bytesToHexLower (sha256Bytes oldBinBytes)
  let newSha := bytesToHexLower (sha256Bytes newBinBytes)
  IO.FS.writeBinFile binPath oldBinBytes
  let _ ← chmod binPath 0o755
  if hostArch == "x86_64" && !System.Platform.isOSX then
    let rejected := s!"{testDir}/incompatible"
    let prev := binPath ++ ".prev"
    IO.FS.writeFile prev "rollback"
    -- --version would succeed. Neither a real SIGILL nor a failure with
    -- misleading usage text can take the compatibility fallback.
    for failure in #["kill -ILL $$", "exit 132", "exit 126", "exit 127", "exit 124",
                     "echo 'configuration error' >&2; exit 2",
                     "echo 'unknown option --other; usage: --preflight-startup' >&2; exit 2"] do
      let usage := if failure.startsWith "echo" then "" else
        "echo 'unrecognized option --preflight-startup' >&2\n"
      IO.FS.writeFile rejected ("#!/bin/sh\nulimit -c 0\n[ \"$1\" = --version ] && exit 0\n" ++
        usage ++ failure ++ "\n")
      let result ← atomicSwapExecutableFromFile binPath prev rejected true
      let live ← IO.FS.readBinFile binPath
      let backup ← IO.FS.readFile prev
      check s!"failed preflight ({failure}) preserves live node and rollback copy"
        (!result.isOk && live == oldBinBytes && backup == "rollback")
    let legacy := s!"{testDir}/legacy"
    IO.FS.writeFile legacy ("#!/bin/sh\n[ \"$1\" = --version ] && exit 0\n" ++
      "echo 'unrecognized option --preflight-startup' >&2\nexit 2\n")
    let accepted ← atomicSwapExecutableFromFile (legacy ++ ".installed") prev legacy true
    check "explicit unrecognized preflight option permits --version" accepted.isOk
    -- A regular file as the parent forces ENOTDIR even when running as root.
    let failed ← atomicSwapExecutableFromFile binPath (prev ++ "/impossible") "/bin/true" true
    let entries ← (System.FilePath.mk testDir / "bin").readDir
    let copyFailed := match failed with
      | .error msg => msg.contains "backup .prev failed: copy failed"
      | .ok () => false
    check "backup copy failure aborts promotion and cleans the staged node"
      (copyFailed && (← IO.FS.readBinFile binPath) == oldBinBytes &&
       (← IO.FS.readFile prev) == "rollback" && entries.size == 2)
  let cliScriptBytes := "#!/bin/sh\necho \"9.9.9\"\n".toUTF8
  let cliSha := bytesToHexLower (sha256Bytes cliScriptBytes)

  -- Repeated same-version downloads used to overwrite both agy and agy.prev.
  let agyRoot := s!"{testDir}/staged-tools"
  let agyBin := s!"{agyRoot}/bin"
  let agyPath := s!"{agyRoot}/agy/9.9.9/agy"
  let download := s!"{testDir}/agy-download"
  let installAgy := fun (bytes : ByteArray) => do
    IO.FS.writeBinFile download bytes
    installDownloadedHarnessFromFile agyRoot agyBin {
      name := "agy", bin := "agy", version := "9.9.9", sha256 := bytesToHexLower (sha256Bytes bytes)
    } download
  check "staged agy reports the requested version" (← installAgy cliScriptBytes).isOk
  IO.FS.writeFile (agyPath ++ ".prev") "rollback"
  for broken in #[mkDummyElf64 hostArch "invalid", "#!/bin/sh\necho 1.5.18\n".toUTF8] do
    let result ← installAgy broken
    check "hash-matching broken agy preserves both generations and launcher"
      (!result.isOk && (← IO.FS.readBinFile s!"{agyBin}/agy") == cliScriptBytes &&
       (← IO.FS.readFile (agyPath ++ ".prev")) == "rollback" &&
       (← (System.FilePath.mk s!"{agyRoot}/agy/9.9.9").readDir).size == 2)


  let mockPort : UInt16 := 19537
  let lfd ← OrbNode.Posix.tcpListen "127.0.0.1" mockPort
  let stopRef ← IO.mkRef false
  let serveBadBinRef ← IO.mkRef true
  let targetShaRef ← IO.mkRef newSha
  let forceCliRef ← IO.mkRef false
  let cordonedHbRef ← IO.mkRef false
  let lastHbReportRef ← IO.mkRef (none : Option JVal)
  let srvTask ← IO.asTask (prio := Task.Priority.dedicated) do
    while !(← stopRef.get) do
      let cfd ← OrbNode.Posix.tcpAccept lfd 100
      if cfd != 0xFFFFFFFF then
        try
          let rawReq ← readAllReq cfd
          let firstLine := (rawReq.splitOn "\r\n").headD ""
          let path := ((firstLine.splitOn " ")[1]?).getD "/"
          if path.startsWith "/api/node-releases/heartbeat" then
            let bodyPart :=
              match rawReq.splitOn "\r\n\r\n" with
              | _ :: rest => String.intercalate "\r\n\r\n" rest
              | [] => "{}"
            if let .ok jv := OrbBin.Json.parse bodyPart then
              lastHbReportRef.set (some jv)
            let curTarget ← targetShaRef.get
            let forceCli ← forceCliRef.get
            let hbCord ← cordonedHbRef.get
            let respJson := JVal.obj #[
              ("ok", .bool true),
              ("cordoned", .bool hbCord),
              ("force_cli_sync", .bool forceCli),
              ("release_manifest", .obj #[
                ("version", .nat 1),
                ("build_sha", .str "deadbeef"),
                ("force_cli_sync", .bool forceCli),
                ("startup_window_secs", .uint64 30),
                ("binaries", .obj #[
                  ("sandboxed-node", .obj #[
                    ("sha256", .str curTarget),
                    ("url", .str "/api/node-releases/binaries/sandboxed-node"),
                    ("size_bytes", .uint64 newBinBytes.size.toUInt64),
                    ("arch", .str hostArch)
                  ])
                ]),
                ("cli_bundle", .obj #[
                  ("profile", .str "test"),
                  ("version", .str "cli-v9"),
                  ("harnesses", .obj #[
                    ("agy", .obj #[
                      ("bin", .str "agy"),
                      ("version", .str "9.9.9"),
                      ("url", .str "/api/test-cli/agy"),
                      ("sha256", .str cliSha),
                      ("format", .str "raw")
                    ])
                  ])
                ])
              ])
            ]
            writeHttpResp cfd 200 "application/json" (renderCompact respJson).toUTF8
          else if path.startsWith "/api/node-releases/binaries/sandboxed-node" then
            let bad ← serveBadBinRef.get
            if bad then
              writeHttpResp cfd 200 "application/octet-stream" (mkDummyElf64 hostArch "corrupted-bytes")
            else
              writeHttpResp cfd 200 "application/octet-stream" newBinBytes
          else if path.startsWith "/api/test-cli/agy" then
            writeHttpResp cfd 200 "application/octet-stream" cliScriptBytes
          else
            writeHttpResp cfd 404 "text/plain" "not found".toUTF8
        finally
          OrbNode.Posix.fdClose cfd
  try
    setenvVar "SANDBOXED_NODE_UPDATE_BIN_PATH" binPath
    let coreUrl := s!"http://127.0.0.1:{mockPort}"

    -- 5a. Corrupted download must be rejected on sha256 mismatch and leave binary untouched
    let badRes ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none true 0 0 false
    let afterBadBytes ← IO.FS.readBinFile binPath
    let stAfterBad ← loadAutoUpdateState stateDir
    check "sha256 mismatch rejects download and preserves existing binary"
      (!badRes && afterBadBytes == oldBinBytes && stAfterBad.pending?.isNone && stAfterBad.lastError?.isSome)

    -- 5b. Valid download atomically swaps binary, preserves .prev backup, and records pending_update
    serveBadBinRef.set false
    let okSwap ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none true 0 0 false
    let swappedBytes ← IO.FS.readBinFile binPath
    let prevBytes ← IO.FS.readBinFile (binPath ++ ".prev")
    let stAfterSwap ← loadAutoUpdateState stateDir
    check "idle pull downloads, verifies sha256, swaps binary atomically, and keeps .prev backup"
      (okSwap && swappedBytes == newBinBytes && prevBytes == oldBinBytes &&
       stAfterSwap.pending?.map (·.targetSha256) == some newSha)

    -- 5c. Startup crash rollback: first boot sets bootAttempts=1, second boot before first heartbeat restores .prev!
    let act1 ← handleStartupUpdateCheck stateDir
    let act2 ← handleStartupUpdateCheck stateDir
    let restoredBytes ← IO.FS.readBinFile binPath
    let stAfterRollback ← loadAutoUpdateState stateDir
    check "crash before first heartbeat automatically restores .prev and quarantines failed sha256"
      (act1 == .normal && act2 == .rolledBack "startup_crash_before_heartbeat" &&
       restoredBytes == oldBinBytes &&
       stAfterRollback.pending?.isNone &&
       stAfterRollback.quarantinedSha256? == some newSha &&
       stAfterRollback.lastRollbackReason? == some "startup_crash_before_heartbeat")

    -- 5d. Next heartbeat reports rollback reason to Core and does NOT re-download quarantined sha256;
    --     simultaneously resyncs the drifted `agy` CLI bundle!
    let noLoop ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none true 0 0 false
    let reported? ← lastHbReportRef.get
    let reportedReason := reported?.bind (·.field? "auto_update") |>.bind (·.fieldStr? "rollback_reason")
    let agyLink := System.FilePath.mk (managedToolsBinDir stateDir) / "agy"
    let agyExists ← agyLink.pathExists
    let localVers ← collectLocalCliVersions stateDir true
    let agyVer := (localVers.find? (fun (k, _) => k == "agy")).map Prod.snd |>.getD ""
    check "post-rollback heartbeat reports rollback_reason, skips quarantined sha, and resyncs drifted CLI bundle"
      (!noLoop && reportedReason == some "startup_crash_before_heartbeat" && agyExists && agyVer == "9.9.9")

    -- 5e. First heartbeat confirmation commits a pending update
    let stNow ← loadAutoUpdateState stateDir
    saveAutoUpdateState stateDir {
      stNow with
      pending? := some {
        targetSha256 := newSha, prevSha256 := oldSha, binaryPath := binPath,
        prevBinaryPath := binPath ++ ".prev", startedAt := 1000, startupWindowSecs := 90, bootAttempts := 1
      }
    }
    confirmFirstHeartbeat stateDir
    let stConfirmed ← loadAutoUpdateState stateDir
    check "confirmFirstHeartbeat clears pending update and records lastUpdateAt"
      (stConfirmed.pending?.isNone && stConfirmed.lastUpdateAt?.isSome)

    -- 5f. Busy node (`runningJobs > 0 || queuedJobs > 0`) still syncs drifted CLI harnesses without restarting
    discard <| (IO.FS.removeFile agyLink).toBaseIO
    invalidateCliVersionCache
    let busySync ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none true 3 2 false
    let busyVers ← collectLocalCliVersions stateDir true
    let busyAgyVer := (busyVers.find? (fun (k, _) => k == "agy")).map Prod.snd |>.getD ""
    check "busy node resyncs drifted CLI bundle without staging daemon binary update"
      (!busySync && (← agyLink.pathExists) && busyAgyVer == "9.9.9")

    -- 5g. `force_cli_sync` updates drifted CLI harnesses even when cordoned or `autoUpdateEnabled == false`
    discard <| (IO.FS.removeFile agyLink).toBaseIO
    invalidateCliVersionCache
    cordonedHbRef.set true
    let blockedCordoned ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none false 5 1 true
    let missingWhileUnforced := !(← agyLink.pathExists)
    forceCliRef.set true
    let forcedSync ← runAutoUpdateTick stateDir coreUrl "test-node" "tok-1" oldSha none false 5 1 true
    let forcedVers ← collectLocalCliVersions stateDir true
    let forcedAgyVer := (forcedVers.find? (fun (k, _) => k == "agy")).map Prod.snd |>.getD ""
    check "force_cli_sync updates drifted CLI bundle even on busy cordoned or auto-update-disabled nodes"
      (!blockedCordoned && missingWhileUnforced && !forcedSync && (← agyLink.pathExists) && forcedAgyVer == "9.9.9")

    -- A late failure after preflight must not starve the next independent
    -- harness or preserve a cache that predates a successful partial sync.
    IO.FS.removeFile agyLink
    let good : CliHarnessSpec := {
      name := "agy", bin := "agy", version := "9.9.9",
      url := "/api/test-cli/agy", sha256 := cliSha }
    let bad := { good with name := "unavailable", bin := "unavailable", url := "/api/test-cli/missing" }
    let partialSync ← syncCliBundleIfDrifted stateDir coreUrl "tok-1" none
      { version := "partial", harnesses := #[bad, good] } #[]
    let (_, cached) ← cliVersionCache.atomically get
    check "partial bundle progress invalidates stale versions without recording success"
      (!partialSync.isOk && (← agyLink.pathExists) && cached.isEmpty &&
        (← loadAutoUpdateState stateDir).lastSyncedCliVer? != some "partial")

    -- REG-036: a heartbeat does not wait for a CLI that is slow to print its version.
    IO.FS.writeFile agyLink "#!/bin/sh\nsleep 2\necho 9.9.8\n"
    IO.setAccessRights agyLink { user := { read := true, write := true, execution := true } }
    cliVersionCache.atomically (set ((1 : UInt64), #[("agy", "9.9.7")]))
    let began ← IO.monoMsNow
    let first ← heartbeatCliVersions stateDir
    let second ← heartbeatCliVersions stateDir
    let waited := (← IO.monoMsNow) - began
    let mut refreshed := ""
    for _ in [0:300] do
      let (at_, now_) ← cliVersionCache.atomically get
      if at_ > 1 then
        refreshed := (now_.find? (·.1 == "agy")).map Prod.snd |>.getD ""
        break
      IO.sleep 50
    check "a heartbeat returns the known versions at once and refreshes them in the background"
      (waited < 1000 && first == #[("agy", "9.9.7")] && second == first && refreshed == "9.9.8")
    -- An update that lands while a refresh is running wins over what the refresh read before it.
    for _ in [0:100] do
      if !(← cliVersionRefreshing.atomically get) then break
      IO.sleep 50
    cliVersionCache.atomically (set ((1 : UInt64), #[("agy", "9.9.7")]))
    discard <| heartbeatCliVersions stateDir
    IO.sleep 300
    invalidateCliVersionCache
    for _ in [0:300] do
      if !(← cliVersionRefreshing.atomically get) then break
      IO.sleep 50
    check "a refresh that began before an update does not publish the old versions"
      ((← cliVersionCache.atomically get).2.isEmpty && !(← cliVersionRefreshing.atomically get))
    -- The same for the other reader, which the update tick and the admin sync use.
    let reading ← IO.asTask (prio := .dedicated) (collectLocalCliVersions stateDir true)
    IO.sleep 300
    invalidateCliVersionCache
    let old ← IO.ofExcept (← IO.wait reading)
    check "a direct read that began before an update does not publish the old versions either"
      (old.any (·.1 == "agy") && (← cliVersionCache.atomically get).2.isEmpty)
  finally
    unsetenvVar "SANDBOXED_NODE_UPDATE_BIN_PATH"
    stopRef.set true
    let _ ← IO.wait srvTask
    OrbNode.Posix.fdClose lfd

  -- 6. Streaming file download budgets, chunked decoding, cross-origin redirect auth stripping,
  --    and bounded-cap fail-closed cleanup
  check "CLI and binary streaming download budgets exceed 64 MiB while staying strictly bounded"
    (cliDownloadMaxBytes == 512 * 1024 * 1024 && binaryDownloadMaxBytes == 256 * 1024 * 1024)

  let bigChunk := ByteArray.mk (Array.replicate 49152 (0x61 : UInt8))
  let bigPayload := bigChunk ++ bigChunk ++ bigChunk -- 147,456 bytes (> 2 * 64 KiB read chunks)
  let bigSha := bytesToHexLower (sha256Bytes bigPayload)
  let dlPort1 : UInt16 := 19538
  let dlPort2 : UInt16 := 19539
  let lfd1 ← OrbNode.Posix.tcpListen "127.0.0.1" dlPort1
  let lfd2 ← OrbNode.Posix.tcpListen "127.0.0.1" dlPort2
  let dlStopRef ← IO.mkRef false
  let port2SawAuthRef ← IO.mkRef false
  let srv1 ← IO.asTask (prio := Task.Priority.dedicated) do
    while !(← dlStopRef.get) do
      let cfd ← OrbNode.Posix.tcpAccept lfd1 100
      if cfd != 0xFFFFFFFF then
        try
          let rawReq ← readAllReq cfd
          let firstLine := (rawReq.splitOn "\r\n").headD ""
          let path := ((firstLine.splitOn " ")[1]?).getD "/"
          if path == "/redirect-chunked" then
            writeHttpRedirect cfd s!"http://127.0.0.1:{dlPort2}/chunked-payload"
          else if path == "/fixed-large" then
            writeHttpResp cfd 200 "application/octet-stream" bigPayload
          else
            writeHttpResp cfd 404 "text/plain" "not found".toUTF8
        finally
          OrbNode.Posix.fdClose cfd
  let srv2 ← IO.asTask (prio := Task.Priority.dedicated) do
    while !(← dlStopRef.get) do
      let cfd ← OrbNode.Posix.tcpAccept lfd2 100
      if cfd != 0xFFFFFFFF then
        try
          let rawReq ← readAllReq cfd
          if (rawReq.toLower.splitOn "authorization:").length > 1 then
            port2SawAuthRef.set true
          let firstLine := (rawReq.splitOn "\r\n").headD ""
          let path := ((firstLine.splitOn " ")[1]?).getD "/"
          if path == "/chunked-payload" then
            writeHttpChunkedResp cfd "application/octet-stream" #[bigChunk, bigChunk, bigChunk]
          else
            writeHttpResp cfd 404 "text/plain" "not found".toUTF8
        finally
          OrbNode.Posix.fdClose cfd
  try
    let dlDestOk := s!"{testDir}/stream-ok.bin"
    let okRes ← downloadToFileFollowingRedirects
      s!"http://127.0.0.1:{dlPort1}/redirect-chunked"
      #[("Authorization", "Bearer top-secret-token")]
      dlDestOk 10000 (256 * 1024) 5
    let okSha := (← sha256FileFast dlDestOk).getD ""
    let leakedAuth ← port2SawAuthRef.get
    check "downloadToFileFollowingRedirects streams multi-chunk redirected payload and strips cross-origin auth"
      (match okRes with
       | .ok (200, _, written) => written == bigPayload.size && okSha == bigSha && !leakedAuth
       | _ => false)

    let dlDestOverCl := s!"{testDir}/stream-over-cl.bin"
    let overClRes ← downloadToFileFollowingRedirects
      s!"http://127.0.0.1:{dlPort1}/fixed-large" #[] dlDestOverCl 10000 (64 * 1024) 5
    let overClExists ← (System.FilePath.mk dlDestOverCl).pathExists
    check "downloadToFileFollowingRedirects rejects Content-Length over budget and leaves no partial file"
      (match overClRes with
       | .error e => (e.splitOn "maxRespBytes budget").length > 1 && !overClExists
       | .ok _ => false)

    let dlDestOverChunk := s!"{testDir}/stream-over-chunk.bin"
    let overChunkRes ← downloadToFileFollowingRedirects
      s!"http://127.0.0.1:{dlPort2}/chunked-payload" #[] dlDestOverChunk 10000 (64 * 1024) 5
    let overChunkExists ← (System.FilePath.mk dlDestOverChunk).pathExists
    check "downloadToFileFollowingRedirects rejects chunked payload over budget and removes partial file"
      (match overChunkRes with
       | .error e => (e.splitOn "maxRespBytes budget").length > 1 && !overChunkExists
       | .ok _ => false)
  finally
    dlStopRef.set true
    let _ ← IO.wait srv1
    let _ ← IO.wait srv2
    OrbNode.Posix.fdClose lfd1
    OrbNode.Posix.fdClose lfd2

  -- Stale broken managed wrapper (pointing at a pruned Codex directory) is auto-pruned;
  -- a valid wrapper pointing at an existing binary is preserved.
  let staleWrap := System.FilePath.mk s!"{testDir}/stale-codex"
  IO.FS.writeFile staleWrap
    s!"#!/bin/sh\nV={testDir}/missing-0.166.0/vendor/x86_64-unknown-linux-musl\nPATH=\"$V/codex-path:$PATH\" CODEX_MANAGED_BY_NPM=1 exec \"$V/bin/codex\" \"$@\"\n"
  let promotion ← IO.FS.Handle.mk (staleWrap.toString ++ ".install.lock") .append
  promotion.lock
  try
    check "legacy pruning leaves the installer's launcher alone during promotion"
      (!(← pruneBrokenManagedWrapper staleWrap "codex") && (← staleWrap.pathExists))
  finally
    promotion.unlock
  let prunedStale ← pruneBrokenManagedWrapper staleWrap "codex"
  let staleGone := !(← staleWrap.pathExists)
  check "pruneBrokenManagedWrapper removes stale codex wrapper with missing target" (prunedStale && staleGone)

  let okRoot := System.FilePath.mk s!"{testDir}/ok-codex-0.176.0"
  IO.FS.createDirAll (okRoot / "bin")
  IO.FS.writeFile (okRoot / "bin" / "codex") "#!/bin/sh\necho ok\n"
  let validWrap := System.FilePath.mk s!"{testDir}/valid-codex"
  IO.FS.writeFile validWrap
    s!"#!/bin/sh\nV={okRoot.toString}\nPATH=\"$V/codex-path:$PATH\" CODEX_MANAGED_BY_NPM=1 exec \"$V/bin/codex\" \"$@\"\n"
  let prunedValid ← pruneBrokenManagedWrapper validWrap "codex"
  let validKept ← validWrap.pathExists
  check "pruneBrokenManagedWrapper preserves valid codex wrapper" (!prunedValid && validKept)

end OrbNode.AutoUpdateTests
