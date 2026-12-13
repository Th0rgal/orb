import OrbCore.ResourcesAndSystem

/-! `POST /api/file-resources` for a mission whose workspace lives on a remote node: Core lists
    the node workspace, relays `resolve`/`download` to the node's confined `/jobs/:id/files`,
    refuses `..` before the node sees it, and keeps answering when the node is unreachable. -/

namespace OrbCore.FileResourcesTests

open LeanSys.Posix LeanSys.Http
open OrbBin.Json OrbBin.PosixExt
open OrbCore.Store OrbCore.Managed OrbCore.RemoteFleetAndRelay OrbCore.ResourcesAndSystem

private def check (ok : Bool) (label : String) : IO Unit := do
  unless ok do throw (IO.userError s!"file resources: {label}")

private def remoteMid : String := "74e67cf3-693e-47b5-b6f6-032210a6fac3"
private def deadMid : String := "74e67cf3-693e-47b5-b6f6-032210a6fac4"
private def localMid : String := "74e67cf3-693e-47b5-b6f6-032210a6fac5"
/-- A fork of `remoteMid` that borrows its node workspace (`fork-workspace:`) and has no job yet. -/
private def forkMid : String := "74e67cf3-693e-47b5-b6f6-032210a6fac6"
/-- The same kind of fork, owned by someone who cannot open `remoteMid`. -/
private def foreignForkMid : String := "74e67cf3-693e-47b5-b6f6-032210a6fac7"
private def nodeRoot : String := s!"/var/lib/sandboxed-node/work/{remoteMid}"

private def fileReq (mid action : String) (extra : Array (String × JVal) := #[]) : JVal :=
  .obj (#[("mission_id", JVal.str mid), ("source", JVal.str "workspace"), ("action", JVal.str action)] ++ extra)

private def source? (reply : JVal) (id : String) : Option JVal :=
  ((reply.fieldArr? "sources").getD #[]).find? (fun s => s.fieldStr? "id" == some id)

private def matchPaths (reply : JVal) (index : Nat) : Array String :=
  ((((reply.fieldArr? "results").getD #[])[index]?).bind (·.fieldArr? "matches")).getD #[]
    |>.filterMap (·.fieldStr? "path")

private def byteValues (reply : JVal) : Array Nat :=
  ((reply.fieldArr? "bytes").getD #[]).filterMap JVal.asNat?

/-- Workspace-relative paths: an absolute path only inside the workspace, never `..` or a secret. -/
private def pathRules : IO Unit := do
  let ws := "/srv/ws"
  let owner := "63f51d2e-3d3b-4b8c-9a93-7f711c74fd74"
  let brain := s!".gemini/antigravity-cli/brain/{owner}/"
  for name in #["report.md", "diagram.png", "hero.svg", "hero.SVG"] do
    let path := brain ++ name
    check (nodeFileLink? owner path == some path) "resolve generated node artifact"
    check ((workspaceRelPath? "" owner path).isNone) "artifact does not enable browsing"
  for path in #[brain, brain ++ "scratch/private.md", brain ++ "../report.md",
      brain ++ "credentials.png", brain ++ "credentials.svg", brain ++ "hero.svg.json", brain ++ ".env.md", brain ++ "auth.json",
      brain ++ "report.md.metadata.json", ".gemini/antigravity-cli/brain/other/report.md",
      ".gemini/antigravity-cli/antigravity-oauth-token", ".gemini/settings.json"] do
    check ((nodeFileLink? owner path).isNone) s!"refuse private file {path}"
  for (raw, want) in #[
      ("build/libs/out.jar", some "build/libs/out.jar"),
      ("./build//libs/./out.jar", some "build/libs/out.jar"),
      ("", some ""), (".", some ""),
      ("/srv/ws/build/out.jar", some "build/out.jar"),
      (s!"/var/lib/sandboxed-node/{owner}/oraxen/build/libs/oraxen-1.222.1.jar", some "oraxen/build/libs/oraxen-1.222.1.jar"),
      ("/srv/other/out.jar", none), ("/etc/passwd", none), ("/", none), ("/srv/ws", none),
      ("../out.jar", none), ("build/../../out.jar", none), ("/srv/ws/../etc/passwd", none),
      (".env", none), ("config/.env.local", none), ("keys/server.pem", none), (".git/config", none),
      (".ssh/id_ed25519", none), ("a\x01b", none)] do
    let got := workspaceRelPath? ws owner raw
    check (got == want) s!"workspaceRelPath? {raw}: {got} (want {want})"

def run (root : String) : IO Unit := do
  pathRules
  let workDir := s!"{root}/file-resources"
  IO.FS.createDirAll workDir
  let .ok store ← openCoreStore s!"{workDir}/store" 0 "prod"
    | throw (IO.userError "file resources: open store")
  let .ok mc ← openManagedComputeStore s!"{workDir}/managed.db"
    | throw (IO.userError "file resources: open managed store")
  ensureDurableJobsTable store
  let sql (q : String) (params : Array String) : IO Unit := do
    match ← execParamQuery store.missionsDb q params with
    | .ok _ => pure ()
    | .error e => throw (IO.userError s!"file resources: {q}: {e}")

  -- A workspace on this host, and a project folder that stays listed when a node is down.
  let localWs := s!"{workDir}/local-ws"
  IO.FS.createDirAll s!"{localWs}/artifacts"
  IO.FS.writeBinFile s!"{localWs}/artifacts/y.png" (ByteArray.mk #[1, 2, 3])
  IO.FS.createDirAll s!"{store.rootDir}/project-files/frproj"

  sql "INSERT INTO missions(id,title,status,backend,working_directory,owner_user_id) VALUES(?1,'remote','completed','antigravity','','owner');" #[remoteMid]
  sql "INSERT INTO missions(id,title,status,backend,working_directory,project,owner_user_id) VALUES(?1,'dead','completed','antigravity','','frproj','owner');" #[deadMid]
  sql "INSERT INTO missions(id,title,status,backend,working_directory,owner_user_id) VALUES(?1,'local','completed','codex',?2,'owner');" #[localMid, localWs]
  sql "INSERT INTO missions(id,title,status,backend,working_directory,tags,owner_user_id) VALUES(?1,'fork','completed','opencode','',?2,'owner');"
    #[forkMid, s!"[\"remote-node:frnode\",\"fork-of:{remoteMid}\",\"fork-workspace:{remoteMid}\"]"]
  sql "INSERT INTO missions(id,title,status,backend,working_directory,tags,owner_user_id) VALUES(?1,'foreign fork','completed','opencode','',?2,'stranger');"
    #[foreignForkMid, s!"[\"remote-node:frnode\",\"fork-workspace:{remoteMid}\"]"]
  IO.FS.writeFile s!"{localWs}/.env" "SECRET=1"
  sql "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES('job-fr-1',?1,'frnode','succeeded','2026-11-30T10:00:00Z');" #[remoteMid]
  sql "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES('job-fr-2',?1,'frdead','succeeded','2026-11-30T10:00:00Z');" #[deadMid]
  -- A mission with a workspace on this host keeps it even if it once ran on a node.
  sql "INSERT INTO remote_node_jobs(job_id,mission_id,node_id,state,updated_at) VALUES('job-fr-3',?1,'frnode','succeeded','2026-11-30T10:00:00Z');" #[localMid]

  -- Fake node: only `POST /jobs/job-fr-1/files`, answering like `OrbNode.FileBrowser`.
  let .ok (listenFd, nodePort) ← tcpListen "127.0.0.1" 0 32
    | throw (IO.userError "file resources: tcpListen failed")
  let stopRef ← IO.mkRef false
  let seenRef ← IO.mkRef (#[] : Array String)
  let pngEntry := JVal.obj #[
    ("name", .str "x.png"), ("path", .str "artifacts/x.png"), ("kind", .str "file"),
    ("size", JVal.nat 4), ("modified", JVal.nat 1764500000)]
  let mockTask ← IO.asTask (prio := .dedicated) do
    while !(← stopRef.get) do
      match ← tcpAcceptPoll listenFd 40 with
      | .error _ => pure ()
      | .ok cfd =>
        match ← readHttpRequestFromFd cfd none 2000 with
        | .error _ => discard <| closeFd cfd
        | .ok req =>
          let jv := (OrbBin.Json.parseBytes req.bodySlice.toByteArray).toOption.getD (.obj #[])
          seenRef.modify (·.push s!"{req.method} {req.path} {renderCompact jv}")
          let action := (jv.fieldStr? "action").getD ""
          let (stLine, body) : String × String :=
            if !(req.method == "POST" && req.path == "/jobs/job-fr-1/files") then
              ("404 Not Found", "Job not found")
            else if action == "roots" then
              ("200 OK", renderCompact (.obj #[("path", .str nodeRoot)]))
            else if action == "resolve" then
              let rows := (((jv.fieldArr? "paths").getD #[]).filterMap JVal.asStr?).map fun p =>
                JVal.obj #[("reference", .str p), ("matches", .arr (if p == "artifacts/x.png" then #[pngEntry] else #[]))]
              ("200 OK", renderCompact (.obj #[("results", .arr rows)]))
            else if action == "download" && jv.fieldStr? "path" == some "artifacts/x.png" then
              ("200 OK", "{\"bytes\":[137,80,78,71],\"next\":4,\"size\":4}")
            else
              ("400 Bad Request", "File is unavailable")
          let b := body.toUTF8
          let wire := (s!"HTTP/1.1 {stLine}\r\nContent-Type: application/json\r\nContent-Length: {b.size}\r\nConnection: close\r\n\r\n").toUTF8 ++ b
          discard <| writeAll cfd wire false
          discard <| closeFd cfd
    discard <| closeFd listenFd

  -- `frdead` points at a closed port: an unreachable node.
  OrbBin.PosixExt.setenvVar "SANDBOXED_REMOTE_NODES"
    s!"frnode=http://127.0.0.1:{nodePort}|ORB_FILE_RESOURCES_TEST_TOKEN,frdead=http://127.0.0.1:1|ORB_FILE_RESOURCES_TEST_TOKEN"
  OrbBin.PosixExt.setenvVar "ORB_FILE_RESOURCES_TEST_TOKEN" "file-resources-test-token"

  let postAs (caller : String) (legacy : Bool) (body : JVal) : IO (Nat × JVal) := do
    let (st, _, bytes) ← handleFileResourcesPost store workDir caller "" legacy (some mc) none body
    return (st, (OrbBin.Json.parseBytes bytes).toOption.getD .null)
  let post := postAs "" true

  try
    -- roots lists the node workspace, with the node's root and machine.
    let (rootsSt, roots) ← post (fileReq remoteMid "roots")
    let ws := (source? roots "workspace").getD .null
    check (rootsSt == 200 && ws.fieldStr? "machine" == some "frnode" && ws.fieldBool? "available" == some true &&
        ws.fieldStr? "path" == some nodeRoot && roots.fieldStr? "default_source" == some "workspace")
      s!"roots lists the node workspace: {rootsSt} {renderCompact roots}"

    -- resolve answers one row per reference, in order; `..` never reaches the node.
    let (resSt, res) ← post (fileReq remoteMid "resolve"
      #[("paths", .arr #[.str "../../etc/passwd", .str "artifacts/x.png", .str "artifacts/missing.png"])])
    check (resSt == 200 && ((res.fieldArr? "results").getD #[]).size == 3 &&
        matchPaths res 0 == #[] && matchPaths res 1 == #["artifacts/x.png"] && matchPaths res 2 == #[] &&
        ((((res.fieldArr? "results").getD #[])[0]?).bind (·.fieldStr? "reference")) == some "../../etc/passwd")
      s!"resolve maps node matches back onto the requested references: {resSt} {renderCompact res}"

    -- download returns the node's bytes in the `{bytes,next,size}` chunk the clients read.
    let (dlSt, dl) ← post (fileReq remoteMid "download" #[("path", .str "artifacts/x.png"), ("offset", JVal.nat 0)])
    check (dlSt == 200 && byteValues dl == #[137, 80, 78, 71] && dl.fieldNat? "size" == some 4 && dl.fieldNat? "next" == some 4)
      s!"download returns the node's bytes: {dlSt} {renderCompact dl}"

    -- A stale explicit source cannot silently download the same path
    -- from the default workspace after transfer or loss of access.
    for fields in #[#[], #[("source", JVal.null)], #[("source", JVal.str "")]] do
      let (status, reply) ← post (.obj (#[("mission_id", .str remoteMid), ("action", .str "download"),
        ("path", .str "artifacts/x.png"), ("offset", JVal.nat 0)] ++ fields))
      check (status == 200 && byteValues reply == #[137, 80, 78, 71]) "default workspace download"
    let beforeStale := (← seenRef.get).size
    let first : FileSourceCandidate := ⟨"workspace", "Default", "workspace", "/", true, none, ""⟩
    let second := { first with id := "earlier:present" }
    check ((selectFileSource? #[first, second] second.id).map (·.id) == some second.id) "select non-default source"
    let (invalidStatus, _) ← post ((fileReq remoteMid "list").setField "source" (.bool false))
    check (invalidStatus == 400) "reject malformed source"
    for action in #["resolve", "read", "download", "list"] do
      let stale := (fileReq remoteMid action #[("path", .str "artifacts/x.png"),
        ("paths", .arr #[.str "artifacts/x.png"])]).setField "source" (.str "earlier:gone")
      let (status, reply) ← post stale
      check (status == 404 && (byteValues reply).isEmpty && (← seenRef.get).size == beforeStale)
        s!"stale source failed closed for {action}"

    -- A path with `..` is refused by Core.
    let seenBefore := (← seenRef.get).size
    let (escSt, _) ← post (fileReq remoteMid "download" #[("path", .str "../x.png")])
    let (escListSt, _) ← post (fileReq remoteMid "list" #[("path", .str "artifacts/../../other")])
    let seen ← seenRef.get
    check (escSt == 400 && escListSt == 400 && seen.size == seenBefore && !seen.any (·.contains ".."))
      s!"a path with `..` is refused before the node: {escSt} {escListSt} {seen}"

    -- Authorization stays in Core: a user without access to the mission gets nothing.
    let (strangerSt, _) ← postAs "stranger" false (fileReq remoteMid "download" #[("path", .str "artifacts/x.png")])
    check (strangerSt == 404 && (← seenRef.get).size == seenBefore) s!"a stranger is refused: {strangerSt}"

    -- An unreachable node does not fail roots: its source is unavailable, the others still list.
    let (deadSt, dead) ← post (fileReq deadMid "roots")
    let deadWs := (source? dead "workspace").getD .null
    check (deadSt == 200 && deadWs.fieldBool? "available" == some false && deadWs.fieldStr? "machine" == some "frdead" &&
        ((source? dead "context").bind (·.fieldBool? "available")) == some true)
      s!"roots survives an unreachable node: {deadSt} {renderCompact dead}"
    let (deadDlSt, _) ← post (fileReq deadMid "download" #[("path", .str "artifacts/x.png")])
    check (deadDlSt == 502) s!"a download from an unreachable node is a gateway error: {deadDlSt}"

    -- A workspace on this host is still served from this host, in the same reply shapes.
    let (locRootsSt, locRoots) ← post (fileReq localMid "roots")
    let locWs := (source? locRoots "workspace").getD .null
    check (locRootsSt == 200 && locWs.fieldStr? "location" == some "orb-core" && (locWs.field? "machine").isNone)
      s!"a local workspace is not replaced by the node: {locRootsSt} {renderCompact locRoots}"
    let (locResSt, locRes) ← post (fileReq localMid "resolve" #[("paths", .arr #[.str "artifacts/y.png", .str "../y.png"])])
    check (locResSt == 200 && matchPaths locRes 0 == #["artifacts/y.png"] && matchPaths locRes 1 == #[])
      s!"local resolve answers `results`: {locResSt} {renderCompact locRes}"
    let (locDlSt, locDl) ← post (fileReq localMid "download" #[("path", .str "artifacts/y.png")])
    check (locDlSt == 200 && byteValues locDl == #[1, 2, 3] && locDl.fieldNat? "size" == some 3 && locDl.fieldNat? "next" == some 3)
      s!"local download answers a `bytes` chunk: {locDlSt} {renderCompact locDl}"
    check ((← seenRef.get).size == seenBefore) "a local workspace never calls the node"

    -- An absolute path inside a workspace on this host resolves; outside it, or a secret, never does.
    let (absSt, abs) ← post (fileReq localMid "resolve" #[("paths", .arr #[
      .str s!"{localWs}/artifacts/y.png", .str s!"{workDir}/store/missions.db", .str ".env", .str s!"{localWs}/.env"])])
    check (absSt == 200 && matchPaths abs 0 == #["artifacts/y.png"] && matchPaths abs 1 == #[] &&
        matchPaths abs 2 == #[] && matchPaths abs 3 == #[])
      s!"local absolute paths stay inside the workspace: {absSt} {renderCompact abs}"
    let (absDlSt, absDl) ← post (fileReq localMid "download" #[("path", .str s!"{localWs}/artifacts/y.png")])
    check (absDlSt == 200 && byteValues absDl == #[1, 2, 3]) s!"an absolute workspace path downloads: {absDlSt}"
    let (secretSt, _) ← post (fileReq localMid "download" #[("path", .str ".env")])
    let (outsideSt, _) ← post (fileReq localMid "download" #[("path", .str s!"{workDir}/store/missions.db")])
    check (secretSt == 400 && outsideSt == 400) s!"secrets and outside paths are refused: {secretSt} {outsideSt}"
    let (rangeSt, range) ← post (fileReq localMid "download" #[("path", .str "artifacts/y.png"), ("offset", JVal.nat 1)])
    check (rangeSt == 200 && byteValues range == #[2, 3] && range.fieldNat? "next" == some 3 && range.fieldNat? "size" == some 3)
      s!"download reads from the offset: {rangeSt} {renderCompact range}"

    -- A fork reads the node workspace it borrows: Core names it to the node and maps the
    -- absolute path the agent linked to a workspace-relative one.
    let forkBefore := (← seenRef.get).size
    let (forkRootsSt, forkRoots) ← post (fileReq forkMid "roots")
    let forkWs := (source? forkRoots "workspace").getD .null
    check (forkRootsSt == 200 && forkWs.fieldStr? "machine" == some "frnode" && forkWs.fieldBool? "available" == some true)
      s!"a fork lists the workspace it borrows: {forkRootsSt} {renderCompact forkRoots}"
    let (forkResSt, forkRes) ← post (fileReq forkMid "resolve" #[("paths", .arr #[
      .str s!"/var/lib/sandboxed-node/{remoteMid}/artifacts/x.png", .str "/etc/passwd.png", .str ".env"])])
    check (forkResSt == 200 && matchPaths forkRes 0 == #["artifacts/x.png"] && matchPaths forkRes 1 == #[] && matchPaths forkRes 2 == #[])
      s!"a fork resolves an absolute link inside the borrowed workspace: {forkResSt} {renderCompact forkRes}"
    let (forkDlSt, forkDl) ← post (fileReq forkMid "download" #[("path", .str s!"/var/lib/sandboxed-node/{remoteMid}/artifacts/x.png")])
    check (forkDlSt == 200 && byteValues forkDl == #[137, 80, 78, 71]) s!"a fork downloads from the borrowed workspace: {forkDlSt}"
    let forkSeen := (← seenRef.get).extract forkBefore (← seenRef.get).size
    check (forkSeen.size == 3 && forkSeen.all (fun r => (r.splitOn s!"\"workspace_owner\":\"{remoteMid}\"").length == 2) &&
        !forkSeen.any (fun r => (r.splitOn "passwd").length > 1 || (r.splitOn ".env").length > 1))
      s!"every fork op names the borrowed workspace and nothing outside it reaches the node: {forkSeen}"

    -- Borrowing never widens access: a fork whose owner cannot open the source mission gets no workspace.
    let foreignBefore := (← seenRef.get).size
    let (foreignSt, foreign) ← postAs "stranger" false (fileReq foreignForkMid "roots")
    check (foreignSt == 200 && (source? foreign "workspace").isNone && (← seenRef.get).size == foreignBefore)
      s!"a fork of a mission its caller cannot open lists no workspace: {foreignSt} {renderCompact foreign}"
    IO.println "PASS file_resources_remote_node_workspace"
  finally
    stopRef.set true
    discard <| IO.wait mockTask
    OrbBin.PosixExt.unsetenvVar "SANDBOXED_REMOTE_NODES"
    OrbBin.PosixExt.unsetenvVar "ORB_FILE_RESOURCES_TEST_TOKEN"

end OrbCore.FileResourcesTests
