import OrbCore.McpGateway
import OrbCore.MissionAttachments

/-! `start_mission` attachments (`docs/specs/mission-attachments.md`), replaying the 10 Dec 2026
    incident: a parent on one node started a child on another machine with a training-pack folder
    (files over the 20 MiB upload cap) and a single file, and the child found no `.paloma/`.
    Both fake nodes answer `POST /machine-transfer/files` with the node's own request code
    (`OrbNode.Transfer.FilesRequest`); the child's node drops one request, as a relay or tunnel can. -/

namespace OrbCore.MissionAttachmentsTests

open LeanSys.Posix LeanSys.Http LeanSys.Auth
open OrbBin.Json OrbBin.PosixExt
open OrbCore.Store OrbCore.Managed OrbCore.MemoryAndCloud

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"mission attachments: {label}")

private def parentMid : String := "a77ac4e0-1210-4000-8000-000000000001"

/-- The node's `/machine-transfer/files` route, minus authentication and the live-job fence. -/
private def serveFiles (workDir method path : String) (jv : JVal) : IO (String × String) := do
  if !(method == "POST" && path == "/machine-transfer/files") then
    return ("404 Not Found", "not found")
  match OrbNode.Transfer.FilesRequest.parse jv with
  | .error e => return ("400 Bad Request", e)
  | .ok fr =>
    match ← fr.run workDir with
    | .ok out => return ("200 OK", renderCompact out)
    | .error e => return ("409 Conflict", e)

/-- A fake node serving `workDir`. The first `dropWrites` block writes are closed unanswered. -/
private def fakeNode (workDir : String) (dropWrites : Nat) (stop : IO.Ref Bool) (dropped : IO.Ref Nat) :
    IO (UInt16 × Task (Except IO.Error Unit)) := do
  let .ok (listenFd, port) ← tcpListen "127.0.0.1" 0 32
    | throw (IO.userError "mission attachments: tcpListen failed")
  let task ← IO.asTask (prio := .dedicated) do
    while !(← stop.get) do
      match ← tcpAcceptPoll listenFd 40 with
      | .error _ => pure ()
      | .ok cfd =>
        match ← readHttpRequestFromFd cfd none 5000 with
        | .error _ => discard <| closeFd cfd
        | .ok req =>
          let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
          let isWrite := ((jv.field? "operation").bind (·.fieldStr? "op")) == some "write"
          if isWrite && (← dropped.get) < dropWrites then
            dropped.modify (· + 1)
            discard <| closeFd cfd
          else
            let (status, body) ← serveFiles workDir req.method req.path jv
            let ct := if status == "200 OK" then "application/json" else "text/plain"
            let b := body.toUTF8
            let wire := (s!"HTTP/1.1 {status}\r\nContent-Type: {ct}\r\nContent-Length: {b.size}\r\nConnection: close\r\n\r\n").toUTF8 ++ b
            discard <| writeAll cfd wire false
            discard <| closeFd cfd
    discard <| closeFd listenFd
  return (port, task)

private def fileAttachment (kind path : String) : JVal :=
  .obj #[("kind", .str kind), ("path", .str path)]

private def errorCode (reply : JVal) : Option String :=
  ((reply.field? "error").getD .null).fieldStr? "code"

private def sha (path : String) : IO String := do
  return bytesToHexLower (sha256Bytes (← IO.FS.readBinFile path))

def run (root : String) : IO Unit := do
  let base := s!"{root}/mission-attachments"
  let nodeA := s!"{base}/node-a"
  let nodeB := s!"{base}/node-b"
  IO.FS.createDirAll nodeB
  let .ok store ← openCoreStore s!"{base}/core"
    | throw (IO.userError "mission attachments: open store")
  let sql (q : String) (params : Array String := #[]) : IO (Array (Array String)) := do
    match ← execParamQuery store.missionsDb q params with
    | .ok rows => pure rows
    | .error e => throw (IO.userError s!"mission attachments: {q}: {e}")
  discard <| sql "INSERT INTO users(id,username,password_hash,role) VALUES('att-owner','att-owner','synthetic-hash','admin');"
  discard <| sql ("INSERT INTO missions(id,title,status,backend,working_directory,placement_kind,tags,owner_user_id) " ++
    "VALUES(?1,'trainer','active','claudecode','','remote','[\"remote-node:attnode-a\"]','att-owner');") #[parentMid]

  -- The parent's workspace on node A: a training pack with a 21 MiB file (over the 20 MiB
  -- upload cap and the node's 16 MiB request cap), a nested file and a secret, plus one file.
  let ws := s!"{nodeA}/{parentMid}"
  IO.FS.createDirAll s!"{ws}/pack/sub"
  IO.FS.createDirAll s!"{ws}/data"
  let dd ← IO.Process.output {
    cmd := "dd", args := #["if=/dev/urandom", s!"of={ws}/pack/weights.bin", "bs=1048576", "count=21", "status=none"] }
  check (dd.exitCode == 0) "fixture: a 21 MiB file"
  IO.FS.writeFile s!"{ws}/pack/sub/config.json" "{\"lr\":0.001}\n"
  IO.FS.writeFile s!"{ws}/pack/.env" "HF_TOKEN=synthetic\n"
  IO.FS.writeFile s!"{ws}/data/labels.csv" "id,label\n1,cat\n"

  let stop ← IO.mkRef false
  let droppedA ← IO.mkRef 0
  let droppedB ← IO.mkRef 0
  let (portA, taskA) ← fakeNode nodeA 0 stop droppedA
  let (portB, taskB) ← fakeNode nodeB 1 stop droppedB
  -- The fleet is this test's own; whatever an earlier test configured comes back afterwards.
  let savedEnv ← #["SANDBOXED_REMOTE_NODES_ENABLED", "SANDBOXED_REMOTE_NODES"].mapM fun k => do
    return (k, ← IO.getEnv k)
  setenvVar "SANDBOXED_REMOTE_NODES_ENABLED" "true"
  setenvVar "SANDBOXED_REMOTE_NODES"
    s!"attnode-a=http://127.0.0.1:{portA}|ORB_ATTACHMENTS_TEST_TOKEN,attnode-b=http://127.0.0.1:{portB}|ORB_ATTACHMENTS_TEST_TOKEN"
  setenvVar "ORB_ATTACHMENTS_TEST_TOKEN" "attachments-test-token"

  let fleet : ManagedFleetState := {}
  let claims : McpSessionClaims := {
    sessionId := "attachments-session", missionId := parentMid, role := "coordinator", expiresAt := 2000 }
  let start (extra : Array (String × JVal)) : IO JVal := do
    let raw ← OrbCore.McpGateway.dispatchMcpToolCall store none none none fleet base claims
      "start_mission" (.obj (#[("title", JVal.str "train")] ++ extra)) 1000
    return (OrbBin.Json.parse raw).toOption.getD .null
  let missionCount : IO Nat := do return (← sql "SELECT id FROM missions;").size - 1
  let toNodeB (atts : Array JVal) : Array (String × JVal) :=
    #[("remote_node_id", .str "attnode-b"), ("attachments", .arr atts)]

  try
    -- Refused before anything is created: `..`, a protected file, a path outside the
    -- workspace and the controller chip. A missing file fails the copy. No child either way.
    let before ← missionCount
    for (bad, label) in #[
        (fileAttachment "file" "../escape", "a `..` path"),
        (fileAttachment "file" "pack/.env", "a protected file"),
        (fileAttachment "folder" "/etc", "an absolute path outside the workspace"),
        (JVal.obj #[("kind", .str "controller")], "the controller chip")] do
      let reply ← start (toNodeB #[bad])
      check (errorCode reply == some "attachment_refused") s!"{label} is refused: {renderCompact reply}"
    let missing ← start (toNodeB #[fileAttachment "file" "data/missing.csv"])
    check (errorCode missing == some "attachment_failed") s!"a missing file fails loudly: {renderCompact missing}"
    check ((← missionCount) == before) "a refused or failed attachment starts no child"
    let onB := ((← System.FilePath.readDir (System.FilePath.mk nodeB)).map (·.fileName)).filter (· != ".transfers")
    check onB.isEmpty s!"nothing is placed on the child's machine for a refused child: {onB}"

    -- The incident: parent on node A, child on node B, a folder and a file (named by its
    -- absolute path on the parent's node).
    let reply ← start (toNodeB #[
      fileAttachment "folder" "pack/",
      fileAttachment "file" s!"/var/lib/sandboxed-node/work/{parentMid}/data/labels.csv"])
    let res := (reply.field? "result").getD .null
    let some child := res.fieldStr? "mission_id"
      | throw (IO.userError s!"mission attachments: child not started: {renderCompact reply}")
    check (res.fieldStr? "remote_node_id" == some "attnode-b") s!"the child runs on node B: {renderCompact res}"
    let placed := s!"{nodeB}/{child}/.paloma/attachments"
    check ((← sha s!"{placed}/pack/weights.bin") == (← sha s!"{ws}/pack/weights.bin"))
      "the 21 MiB file arrives byte-identical"
    check ((← IO.FS.readFile s!"{placed}/pack/sub/config.json") == "{\"lr\":0.001}\n") "the nested file arrives"
    check ((← IO.FS.readFile s!"{placed}/labels.csv") == "id,label\n1,cat\n") "the single file arrives under its name"
    check (!(← (System.FilePath.mk s!"{placed}/pack/.env").pathExists)) "the folder's secret stays behind"
    let atts := (res.fieldArr? "attachments").getD #[]
    check (atts.size == 2 &&
        atts.any (fun a => a.fieldStr? "destination" == some ".paloma/attachments/pack" && a.fieldNat? "files" == some 2) &&
        atts.any (fun a => a.fieldStr? "path" == some "data/labels.csv" && (a.fieldStr? "sha256").isSome))
      s!"the result reports what was attached: {renderCompact res}"
    check (((res.fieldArr? "attachments_skipped").getD #[]).any (fun s => s.fieldStr? "path" == some "pack/.env"))
      s!"the result reports what was left behind: {renderCompact res}"
    check ((← droppedB.get) == 1) "the dropped block write was retried"
    for nodeDir in #[nodeA, nodeB] do
      let areas ← System.FilePath.readDir (System.FilePath.mk s!"{nodeDir}/.transfers")
      for area in areas do
        check (!(← (area.path / "source").pathExists) && !(← (area.path / "destination").pathExists))
          s!"no transfer area is left on {nodeDir}"

    -- A child that shares its parent's node and workspace gets a local copy there.
    let shared ← start #[("attachments", .arr #[fileAttachment "file" "data/labels.csv"])]
    check ((((shared.field? "result").getD .null).fieldStr? "remote_node_id") == some "attnode-a")
      s!"the child inherits node A: {renderCompact shared}"
    check ((← IO.FS.readFile s!"{ws}/.paloma/attachments/labels.csv") == "id,label\n1,cat\n")
      "a child sharing the parent's workspace finds the file in it"
  finally
    for (k, v?) in savedEnv do
      match v? with
      | some v => setenvVar k v
      | none => unsetenvVar k
    stop.set true
    discard <| IO.wait taskA
    discard <| IO.wait taskB
    closeCoreStore store

end OrbCore.MissionAttachmentsTests
