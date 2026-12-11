/-
  OrbNode.Preview: Supervised mission preview server lifecycle & loopback HTTP proxy
  inside `sandboxed-node` (`0 import Lean`, `0 sorryAx`).
  Preview processes run as peers of the agent harness (own process group via `spawnJobPgrp`),
  bound to `127.0.0.1:<port>` only, with bounded TTL and automatic reaping.
-/
import Std.Data.HashMap
import OrbBin.Json
import OrbBin.HttpClient
import OrbNode.Posix

namespace OrbNode.Preview

open OrbBin.Json

def minAutoPort : UInt16 := 3100
def maxAutoPort : UInt16 := 3199
def defaultTtlSecs : UInt64 := 7200
def minTtlSecs : UInt64 := 60
def maxTtlSecs : UInt64 := 28800
def maxConcurrentPreviews : Nat := 8

structure PreviewSlot where
  id        : String
  missionId : String
  label     : String
  cwd       : String
  command   : String
  port      : UInt16
  pid       : UInt64
  logPath   : String
  createdAt : UInt64
  expiresAt : UInt64
  deriving Repr, Inhabited

def validPreviewId (id : String) : Bool :=
  !id.isEmpty && id.length ≤ 64 &&
  id.toList.all fun c => c.isAlphanum || c == '-' || c == '_'

def clampTtlSecs (raw : UInt64) : UInt64 :=
  if raw < minTtlSecs then minTtlSecs
  else if raw > maxTtlSecs then maxTtlSecs
  else raw

def PreviewSlot.toJson (p : PreviewSlot) (alive : Bool) : JVal :=
  .obj #[
    ("id", .str p.id),
    ("mission_id", .str p.missionId),
    ("label", .str p.label),
    ("cwd", .str p.cwd),
    ("command", .str p.command),
    ("port", .int (Int.ofNat p.port.toNat)),
    ("pid", .int (Int.ofNat p.pid.toNat)),
    ("log_path", .str p.logPath),
    ("created_at", .int (Int.ofNat p.createdAt.toNat)),
    ("expires_at", .int (Int.ofNat p.expiresAt.toNat)),
    ("alive", .bool alive)
  ]

def isPortInUse (previews : Std.HashMap String PreviewSlot) (port : UInt16) : Bool :=
  previews.fold (fun acc _ p => acc || p.port == port) false

def allocatePort (previews : Std.HashMap String PreviewSlot) (preferred? : Option UInt16) : Option UInt16 :=
  match preferred? with
  | some p =>
    if p.toNat ≥ 1024 && p.toNat ≤ 65535 && p != 3088 && !isPortInUse previews p then
      some p
    else
      none
  | none => Id.run do
    let mut cur := minAutoPort.toNat
    while cur ≤ maxAutoPort.toNat do
      let cand := cur.toUInt16
      if !isPortInUse previews cand then
        return some cand
      cur := cur + 1
    return none

def isPreviewAlive (p : PreviewSlot) : IO Bool := do
  if p.pid == 0 then return false
  let rc ← OrbNode.Posix.pollPid p.pid
  return rc == 0

/-- Reap any preview whose TTL has expired or whose root process has already exited. -/
def reapDeadOrExpiredPreviews
    (previews : Std.HashMap String PreviewSlot) (now : UInt64) :
    IO (Std.HashMap String PreviewSlot) := do
  let mut out := previews
  for (id, p) in previews.toList do
    let alive ← isPreviewAlive p
    if now ≥ p.expiresAt || !alive then
      if alive && p.pid != 0 then
        OrbNode.Posix.killPgrp p.pid 15
      out := out.erase id
  return out

private def safeCwd (workDir missionId requestedCwd : String) : IO String := do
  let req := requestedCwd.trimAscii.toString
  if !req.isEmpty then
    if ← (System.FilePath.mk req).pathExists then
      return req
  let missionDir := s!"{workDir}/{missionId}"
  if !missionId.isEmpty && (← (System.FilePath.mk missionDir).pathExists) then
    return missionDir
  return workDir

def startPreviewOnNode
    (previews0 : Std.HashMap String PreviewSlot)
    (workDir id missionId label requestedCwd command : String)
    (preferredPort? : Option UInt16)
    (ttlSecs : UInt64)
    (now : UInt64) :
    IO (Except (Nat × String) (Std.HashMap String PreviewSlot × PreviewSlot)) := do
  if !validPreviewId id then
    return .error (400, "invalid preview id")
  let cmd := command.trimAscii.toString
  if cmd.isEmpty then
    return .error (400, "missing preview command")
  let mut previews ← reapDeadOrExpiredPreviews previews0 now
  if let some existing := previews.get? id then
    if existing.pid != 0 then
      OrbNode.Posix.killPgrp existing.pid 15
    previews := previews.erase id
  if previews.size ≥ maxConcurrentPreviews then
    return .error (429, s!"max concurrent previews ({maxConcurrentPreviews}) reached on this node")
  let some port := allocatePort previews preferredPort?
    | return .error (409, "requested preview port is unavailable or port pool exhausted")
  let effCwd ← safeCwd workDir missionId requestedCwd
  let logDir : System.FilePath := System.FilePath.mk s!"{workDir}/.orb-previews"
  discard <| (IO.FS.createDirAll logDir).toBaseIO
  let logPath := s!"{logDir}/{id}.log"
  let inheritedPath := (← IO.getEnv "PATH").getD "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  let inheritedHome := (← IO.getEnv "HOME").getD workDir
  let envKv : Array String := #[
    s!"PATH={inheritedPath}",
    s!"HOME={inheritedHome}",
    s!"PORT={port.toNat}",
    "HOST=127.0.0.1",
    "HOSTNAME=127.0.0.1",
    s!"ORB_PREVIEW_ID={id}",
    s!"ORB_PREVIEW_BASE_PATH=/previews/{id}"
  ]
  let pid ← OrbNode.Posix.spawnJobPgrp "/bin/bash" #["-lc", cmd] envKv effCwd logPath
  if pid == 0 then
    return .error (500, "failed to spawn preview process")
  let effTtl := clampTtlSecs ttlSecs
  let slot : PreviewSlot := {
    id := id
    missionId := missionId
    label := label.trimAscii.toString
    cwd := effCwd
    command := cmd
    port := port
    pid := pid
    logPath := logPath
    createdAt := now
    expiresAt := now + effTtl
  }
  return .ok (previews.insert id slot, slot)

def stopPreviewOnNode
    (previews : Std.HashMap String PreviewSlot) (id : String) :
    IO (Std.HashMap String PreviewSlot × Bool) := do
  match previews.get? id with
  | none => return (previews, false)
  | some p =>
    if p.pid != 0 then
      OrbNode.Posix.killPgrp p.pid 15
      let alive ← isPreviewAlive p
      if alive then
        IO.sleep 150
        if ← isPreviewAlive p then
          OrbNode.Posix.killPgrp p.pid 9
    return (previews.erase id, true)

def readPreviewLogTail (logPath : String) (maxBytes : Nat := 8192) : IO String := do
  match ← (IO.FS.readBinFile logPath).toBaseIO with
  | .error _ => return ""
  | .ok bytes =>
    let slice :=
      if bytes.size ≤ maxBytes then bytes
      else bytes.extract (bytes.size - maxBytes) bytes.size
    return (String.fromUTF8? slice).getD ""

private def isAllowedProxyReqHeader (nameLower : String) : Bool :=
  nameLower == "content-type" ||
  nameLower == "accept" ||
  nameLower == "accept-language" ||
  nameLower == "cookie" ||
  nameLower == "x-forwarded-prefix" ||
  nameLower == "x-forwarded-proto" ||
  nameLower == "x-forwarded-host"

private def isAllowedProxyRespHeader (nameLower : String) : Bool :=
  nameLower == "location" ||
  nameLower == "set-cookie" ||
  nameLower == "cache-control" ||
  nameLower == "etag" ||
  nameLower == "vary"

/-- Forward an HTTP request to `http://127.0.0.1:<port><subpath><query>` outside `Std.Mutex`. -/
def proxyToLocalPreview
    (port : UInt16)
    (method subpath queryStr : String)
    (reqHeaders : Array (String × String))
    (body : ByteArray) :
    IO (Except String (Nat × String × Array (String × String) × ByteArray)) := do
  let normSub :=
    if subpath.isEmpty then "/"
    else if subpath.startsWith "/" then subpath
    else "/" ++ subpath
  let q := if queryStr.isEmpty then "" else "?" ++ queryStr
  let url := s!"http://127.0.0.1:{port.toNat}{normSub}{q}"
  let mut fwdHdrs : Array (String × String) := #[]
  for (k, v) in reqHeaders do
    if isAllowedProxyReqHeader k.toLower then
      fwdHdrs := fwdHdrs.push (k, v)
  match ← OrbBin.HttpClient.sendRequest method url fwdHdrs body 15000 16777216 with
  | .error e => return .error e
  | .ok resp =>
    let mut contentType := "application/octet-stream"
    let mut extraHdrs : Array (String × String) := #[]
    for (k, v) in resp.headers do
      let kl := k.toLower
      if kl == "content-type" then
        contentType := v
      else if isAllowedProxyRespHeader kl then
        extraHdrs := extraHdrs.push (k, v)
    return .ok (resp.status, contentType, extraHdrs, resp.body)

end OrbNode.Preview
