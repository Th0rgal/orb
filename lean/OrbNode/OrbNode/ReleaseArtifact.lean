/-
  OrbNode.ReleaseArtifact: release-binary checks shared by the node auto-updater
  (`OrbNode.AutoUpdate`) and Core's node release endpoint (`OrbCore.NodeRelease`).
  Kept apart from `OrbNode.AutoUpdate`, whose process-wide caches (`initialize`) make
  turbo-lean refuse to reuse it, and everything importing it, from OrbCore.
  (`0 import Lean`, `0 sorryAx`).
-/
import LeanSys.Auth
import Std.Sync.Mutex
import Std.Data.HashMap

namespace OrbNode.AutoUpdate

open LeanSys.Auth

/-- Wire-compatible default for Core-generated Codex jobs. Older nodes run
    this assignment unchanged. New nodes bind it only on explicit opt-in. -/
def codexLauncherPrelude : String := "orb_codex_launcher=codex; "

/-- Process-wide SHA-256 cache of release binaries, keyed by path and validated by size and
    modification time. Defined here, not in `OrbNode.ProcessState`, so that module names no
    file-system type (turbo-lean reads such names as host reads). -/
abbrev FileShaCache := Std.Mutex (Std.HashMap String (UInt64 × IO.FS.SystemTime × String))

/-- Check whether `s` is a valid 64-character lowercase hex SHA-256 digest. -/
def isValidSha256Hex (s : String) : Bool :=
  s.length == 64 && s.toList.all fun c =>
    ('0' ≤ c && c ≤ '9') || ('a' ≤ c && c ≤ 'f')

/-- Normalize architecture names (`amd64` -> `x86_64`, `arm64` -> `aarch64`). -/
def normalizeArch (raw : String) : String :=
  match raw.trimAscii.toString.toLower with
  | "x86_64" | "amd64" => "x86_64"
  | "aarch64" | "arm64" => "aarch64"
  | other => other

/-- Verify Linux 64-bit little-endian ELF header and `e_machine` (`0x003e` for `x86_64`, `0x00b7` for `aarch64`). -/
def verifyLinuxElfArch (bytes : ByteArray) (arch : String) : Bool :=
  if bytes.size < 20 then false
  else
    let magicOk :=
      bytes.get! 0 == 0x7f && bytes.get! 1 == 0x45 &&
      bytes.get! 2 == 0x4c && bytes.get! 3 == 0x46 &&
      bytes.get! 4 == 0x02 && bytes.get! 5 == 0x01
    let machLo := bytes.get! 18
    let machHi := bytes.get! 19
    let machOk :=
      match normalizeArch arch with
      | "x86_64" => machLo == 0x3e && machHi == 0x00
      | "aarch64" => machLo == 0xb7 && machHi == 0x00
      | _ => false
    magicOk && machOk

/-- Extract the leading semver/version token from CLI `--version` output (e.g. `"claude 2.1.322 (Claude Code)"` -> `"2.1.322"`). -/
def normalizeCliVersionToken (raw : String) : String := Id.run do
  let clean := raw.trimAscii.toString
  if clean.isEmpty then return ""
  let tokens := (clean.splitOn " ").filter (!·.isEmpty)
  for tok in tokens do
    let t := (if tok.startsWith "v" || tok.startsWith "V" then (tok.drop 1).toString else tok).trimAscii.toString
    if t.any (· == '.') && t.toList.head?.any Char.isDigit then
      return t
  return clean

/-- Check whether `reported` satisfies `targetVersion`. -/
def cliVersionMatches (reported targetVersion : String) : Bool :=
  let r := reported.trimAscii.toString
  let t := targetVersion.trimAscii.toString
  if r.isEmpty || t.isEmpty then false
  else
    let normR := normalizeCliVersionToken r
    let normT := normalizeCliVersionToken t
    normR == normT

/-- Empty means that this host could not run the CLI or read its version. -/
def probeCliVersion (path : String) : IO String := do
  let .ok out ← (IO.Process.output {
    cmd := "timeout", args := #["-k", "2s", "3s", path, "--version"]
  }).toBaseIO | return ""
  if out.exitCode != 0 then return ""
  let firstLine := ((out.stdout.splitOn "\n").find? (fun ln => !ln.trimAscii.isEmpty)).getD ""
  return normalizeCliVersionToken (firstLine.trimAscii.toString.take 120).toString

/-- Fast SHA-256 hex digest of a file on disk using native `sha256sum` / `shasum -a 256`,
    falling back to pure-Lean `sha256Bytes` when external hash utilities are absent. -/
def sha256FileFast (path : String) : IO (Option String) := do
  let tryCmd (cmd : String) (args : Array String) : IO (Option String) := do
    match ← (IO.Process.output { cmd := cmd, args := args }).toBaseIO with
    | .ok out =>
      if out.exitCode == 0 then
        let tok := ((out.stdout.trimAscii.toString.splitOn " ").head?.getD "").trimAscii.toString.toLower
        if isValidSha256Hex tok then return some tok
      return none
    | .error _ => return none
  if let some h ← tryCmd "sha256sum" #[path] then return some h
  if let some h ← tryCmd "shasum" #["-a", "256", path] then return some h
  match ← (IO.FS.readBinFile path).toBaseIO with
  | .ok bytes => return some (bytesToHexLower (sha256Bytes bytes))
  | .error _ => return none

/-- Read only the first 20 bytes of `path` to check Linux ELF architecture without loading large binaries into RAM. -/
def verifyLinuxElfArchFile (path expectedArch : String) : IO Bool := do
  try
    let h ← IO.FS.Handle.mk path .read
    let hdr ← h.read 20
    return verifyLinuxElfArch hdr expectedArch
  catch _ =>
    return false

end OrbNode.AutoUpdate
