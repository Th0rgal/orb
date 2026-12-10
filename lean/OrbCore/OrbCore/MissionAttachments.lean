/-
  OrbCore.MissionAttachments: `start_mission` / `consult_model` attachments
  (`docs/specs/mission-attachments.md`).

  Files and folders named by the calling mission, relative to its workspace, are copied into
  the child's workspace at `.paloma/attachments/<name>` before the child's first turn. The copy
  is the machine-transfer block protocol (`OrbNode.Transfer.operateTransfer` through
  `OrbCore.MachineTransfer.executeSideTransferOp`), so it reaches Core, static nodes and managed
  VMs (through the relay) alike: a snapshot of the named paths on the caller's machine, 1 MiB
  blocks read there and written on the child's machine, a SHA-256 verification, then `install`.
  Every operation is idempotent, so a dropped request is retried.
  (`0 import Lean`, `0 sorryAx`).
-/
import OrbBin.Json
import OrbBin.PosixExt
import OrbNode.Transfer
import OrbCore.Store
import OrbCore.Managed
import OrbCore.RemoteFleetAndRelay
import OrbCore.RemoteDispatch
import OrbCore.MachineTransfer

namespace OrbCore.MissionAttachments

open OrbBin.Json
open OrbBin.PosixExt
open OrbCore.Store
open OrbCore.Managed
open OrbCore.RemoteFleetAndRelay
open OrbCore.RemoteDispatch
open OrbCore.MachineTransfer
open OrbNode.Transfer (TransferEntry TransferManifest)

def maxAttachments : Nat := 64
def maxAttachmentBytes : UInt64 := 2 * 1024 * 1024 * 1024
def maxAttachmentFiles : Nat := 10000
/-- Tries per transfer operation when the machine cannot be reached (1 s, 2 s, 4 s apart). -/
def attemptsPerOperation : Nat := 4

structure Attachment where
  /-- `file` or `folder`. -/
  kind : String
  /-- Relative to the calling mission's workspace. -/
  path : String
  deriving Repr, BEq

/-- The name the attachment gets under `.paloma/attachments/`. -/
def Attachment.name (a : Attachment) : String :=
  (a.path.splitOn "/").getLastD a.path

/-- A mission workspace: the machine, the mission id naming its folder there
    (`<work root>/<id>` on a node) and the recorded working directory. -/
structure Workspace where
  machine   : MachineTarget
  missionId : String
  workDir   : String := ""

/-- A relative path inside the workspace. An absolute path is accepted when it names the
    workspace through its working directory (`roots`) or through its folder `/<owner>/` on a
    node; anything else, `..`, and protected or secret names are refused. -/
def normalizePath (roots : Array String) (owner raw : String) : Except String String := do
  let p := raw.trimAscii.toString
  let mut rel := p
  if p.startsWith "/" then
    let underRoot (r : String) : Option String :=
      let root := (r.trimAscii.toString.dropEndWhile (· == '/')).toString
      if !root.isEmpty && p.startsWith (root ++ "/") then some (p.drop (root.length + 1)).toString else none
    let underOwner : Option String :=
      if owner.isEmpty then none
      else match p.splitOn s!"/{owner}/" with
        | _ :: rest@(_ :: _) => some (String.intercalate s!"/{owner}/" rest)
        | _ => none
    match (roots.findSome? underRoot).orElse (fun _ => underOwner) with
    | some r => rel := r
    | none => throw "absolute path outside the calling mission's workspace"
  rel := (rel.dropEndWhile (· == '/')).toString
  while rel.startsWith "./" do
    rel := (rel.drop 2).toString
  if !OrbNode.Transfer.validRelativeCheckpointPath rel then
    throw "not a plain relative path inside the calling mission's workspace"
  if (rel.splitOn "/").any OrbNode.Transfer.isProtectedSegment then
    throw "protected or secret files are never attached"
  return rel

/-- Parse `attachments` before anything is rented or created. Errors read
    `<path>: <reason>`. -/
def parseAttachments (raw : JVal) (roots : Array String) (owner : String) :
    Except String (Array Attachment) := do
  let items ← match raw with
    | .null => pure #[]
    | .arr xs => pure xs
    | _ => throw "`attachments` must be an array"
  if items.size > maxAttachments then
    throw s!"at most {maxAttachments} attachments"
  let mut out : Array Attachment := #[]
  for item in items do
    let kind := ((item.fieldStr? "kind").getD "").trimAscii.toString
    let rawPath := ((item.fieldStr? "path").getD "").trimAscii.toString
    if kind == "controller" then
      throw "controller: an `@controller` mention names the project controller, not a file; attach the files themselves or read the board with read_project_board"
    if kind != "file" && kind != "folder" then
      throw s!"{rawPath}: unsupported kind `{kind}` (file or folder)"
    if rawPath.isEmpty then
      throw s!"{kind}: missing path"
    let path ← match normalizePath roots owner rawPath with
      | .ok p => pure p
      | .error e => throw s!"{rawPath}: {e}"
    let a : Attachment := { kind, path }
    if out.any (·.name == a.name) then
      throw s!"{rawPath}: another attachment is also named `{a.name}`"
    out := out.push a
  return out

/-- The calling mission's workspace. A mission on a desktop (`placement:client`) has no
    workspace Core can read. -/
def callerWorkspace (store : CoreStore) (mc? : Option ManagedComputeStore) (callerMid : String) :
    IO (Except String Workspace) := do
  let some m ← getMission? store callerMid
    | return .error "the calling mission does not exist"
  if m.placementKind == "client" then
    return .error "the calling mission runs on a desktop; upload the files from there instead"
  match ← resolveMissionRemoteNode? store mc? callerMid with
  | none => return .ok { machine := .core, missionId := callerMid, workDir := m.workingDirectory }
  | some rn =>
    let node ← match ← resolveConcreteRemoteTargetNode mc? rn (some (store, callerMid)) with
      | .ok n => pure n
      | .error e => return .error s!"the calling mission's machine is unknown ({e})"
    return .ok {
      machine := .node node, missionId := forkWorkspaceOwner callerMid m.tagsJson, workDir := m.workingDirectory }

/-- The absolute roots an attachment path may name its workspace through. -/
def Workspace.roots (ws : Workspace) : Array String :=
  if ws.workDir.trimAscii.isEmpty then #[] else #[ws.workDir]

/-- One transfer operation, retried while the machine cannot be reached (a relay or tunnel
    request lost on the way). Retrying is safe: snapshots and staging return what is already
    there, blocks are written at fixed offsets, `verify` and `install` recheck what landed. -/
private def sideOp (relayHub? : Option RelayHub) (mc? : Option ManagedComputeStore)
    (coreWorkDir transferId side : String) (ws : Workspace) (op : JVal) : IO (Except String JVal) := do
  let mut lastErr := "no attempt"
  for attempt in [0:attemptsPerOperation] do
    if attempt > 0 then
      IO.sleep (1000 * 2 ^ (attempt - 1)).toUInt32
    match ← executeSideTransferOp relayHub? mc? coreWorkDir ws.missionId transferId side ws.machine ws.workDir op
        #[("attachments", .bool true)] with
    | .ok jv => return .ok jv
    | .error (code, msg) =>
      lastErr := msg
      if code != 502 then return .error msg
  return .error lastErr

private def copyAttachments (relayHub? : Option RelayHub) (mc? : Option ManagedComputeStore)
    (coreWorkDir transferId : String) (source dest : Workspace) (atts : Array Attachment) :
    IO (Except String JVal) := do
  let onSource := sideOp relayHub? mc? coreWorkDir transferId "source" source
  let onDest := sideOp relayHub? mc? coreWorkDir transferId "destination" dest
  let snapshot ← match ← onSource (.obj #[("op", .str "snapshot"), ("paths", .arr (atts.map (fun a => JVal.str a.path)))]) with
    | .ok jv => pure jv
    | .error e => return .error s!"cannot read the calling mission's workspace: {e}"
  let some m := TransferManifest.fromJson? snapshot
    | return .error "the calling mission's machine returned an invalid manifest"
  let mut rows : Array JVal := #[]
  let mut files : Array TransferEntry := #[]
  let mut blocks : Array (String × String × UInt64) := #[]
  for a in atts do
    let entries := m.files.filter (fun f => f.path == a.path || f.path.startsWith (a.path ++ "/"))
    let exact := entries.find? (·.path == a.path)
    let isFile := a.kind == "file"
    if isFile && (exact.isNone || entries.size != 1) then
      return .error s!"{a.path}: not a regular file (missing, a folder or a symlink)"
    if !isFile && (entries.isEmpty || exact.isSome) then
      return .error s!"{a.path}: not a folder with files in it (missing, empty, a file or a symlink)"
    let mut bytes : UInt64 := 0
    for f in entries do
      let destPath := a.name ++ (f.path.drop a.path.length).toString
      files := files.push { f with path := destPath }
      blocks := blocks.push (f.path, destPath, f.bytes)
      bytes := bytes + f.bytes
    let row : Array (String × JVal) := #[
      ("path", .str a.path), ("kind", .str a.kind),
      ("destination", .str s!"{OrbNode.Transfer.attachmentsRel}/{a.name}"),
      ("bytes", JVal.uint64 bytes), ("files", JVal.nat entries.size)]
    rows := rows.push (.obj (match exact with
      | some f => row.push ("sha256", .str f.sha256.toLower)
      | none => row))
  let total := files.foldl (fun acc f => acc + f.bytes) (0 : UInt64)
  if total > maxAttachmentBytes then
    return .error s!"attachments total {total} bytes; the limit is {maxAttachmentBytes} (2 GiB)"
  if files.size > maxAttachmentFiles then
    return .error s!"attachments hold {files.size} files; the limit is {maxAttachmentFiles}"
  -- What a folder held but is not copied: protected files, symlinks, sockets and devices.
  let inScope (p : String) := atts.any (fun a => p == a.path || p.startsWith (a.path ++ "/"))
  let skipped : Array JVal :=
    (m.excluded.filter inScope |>.map fun p => JVal.obj #[("path", .str p), ("reason", .str "protected")]) ++
    (m.links.filter (inScope ·.1) |>.map fun (p, _) => JVal.obj #[("path", .str p), ("reason", .str "symlink")]) ++
    (m.skipped.filter (inScope ·.1) |>.map fun (p, r) => JVal.obj #[("path", .str p), ("reason", .str r)])
  let manifest : TransferManifest := { files := files, bytes := total }
  if let .error e := OrbNode.Transfer.validateManifest manifest then
    return .error e
  if let .error e ← onDest (.obj #[("op", .str "stage"), ("manifest", manifest.toJson)]) then
    return .error s!"cannot stage on the child's machine: {e}"
  let blockBytes := OrbNode.Transfer.transferBlockBytes.toUInt64
  for (srcPath, destPath, size) in blocks do
    let mut offset : UInt64 := 0
    while offset < size do
      let offsetJv := JVal.uint64 offset
      let block ← match ← onSource (.obj #[("op", .str "read"), ("path", .str srcPath), ("offset", offsetJv)]) with
        | .ok jv => pure jv
        | .error e => return .error s!"{srcPath}: read failed at byte {offset}: {e}"
      let some data := block.fieldStr? "data"
        | return .error s!"{srcPath}: the calling mission's machine returned no data"
      if let .error e ← onDest (.obj #[("op", .str "write"), ("path", .str destPath), ("offset", offsetJv), ("data", .str data)]) then
        return .error s!"{srcPath}: write failed at byte {offset}: {e}"
      offset := offset + blockBytes
  if let .error e ← onDest (.obj #[("op", .str "verify")]) then
    return .error s!"verification on the child's machine failed: {e}"
  let installed ← match ← onDest (.obj #[("op", .str "install")]) with
    | .ok jv => pure jv
    | .error e => return .error s!"cannot place the files in the child's workspace: {e}"
  if ((installed.fieldArr? "files").getD #[]).size != files.size then
    return .error "the child's machine installed a different set of files"
  return .ok (.obj #[("attachments", .arr rows), ("skipped", .arr skipped)])

/-- Copy `atts` from `source` into `dest`'s `.paloma/attachments/`, then remove both transfer
    areas whatever happened. Errors read `<path>: <reason>` or name the failing step. -/
def stageAttachments (relayHub? : Option RelayHub) (mc? : Option ManagedComputeStore)
    (coreWorkDir : String) (source dest : Workspace) (atts : Array Attachment) :
    IO (Except String JVal) := do
  if atts.isEmpty then return .ok (.obj #[("attachments", .arr #[]), ("skipped", .arr #[])])
  let transferId ← newUuidV4
  let res ← match ← (copyAttachments relayHub? mc? coreWorkDir transferId source dest atts).toBaseIO with
    | .ok r => pure r
    | .error e => pure (.error s!"{e}")
  let discardOp := JVal.obj #[("op", .str "discard")]
  let _ ← sideOp relayHub? mc? coreWorkDir transferId "source" source discardOp
  let _ ← sideOp relayHub? mc? coreWorkDir transferId "destination" dest discardOp
  return res

/-- The note appended to the child's first prompt: where its attachments are. -/
def promptNote (atts : Array Attachment) : String :=
  let names := atts.map fun a => if a.kind == "folder" then s!"{a.name}/" else a.name
  s!"\n\nAttached files are in `{OrbNode.Transfer.attachmentsRel}/`: " ++ String.intercalate ", " names.toList ++ "."

end OrbCore.MissionAttachments
