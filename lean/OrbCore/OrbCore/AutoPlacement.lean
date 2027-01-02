import OrbBin.GoogleAiPlan
import OrbCore.Store
import OrbCore.NodeRelease
import OrbCore.RemoteFleetAndRelay

/-!
  Automatic placement on the static fleet.

  `auto` used to mean "the first configured node". It is now a choice among the
  nodes the mission may use: not excluded by the mission or an ancestor, not
  cordoned, not a control-plane or admin-only node, least busy first. When the
  turn runs a Google AI Ultra plan model, only nodes whose heartbeat `cli_versions`
  advertises the required harness version (`pi >= 1.9.0` or `opencode-v2 >= 2.5.1`)
  are eligible. The choice is made once, when the mission is created, and recorded
  as a concrete node so later turns stay with the workspace.

  An exclusion is a mission tag `exclude-node:<id>`. It binds the mission and
  every descendant.
-/

namespace OrbCore.AutoPlacement

open OrbBin.Json OrbCore.Store OrbCore.LegacyHydrate OrbCore.RemoteFleetAndRelay

private def cell (row : Array String) (i : Nat) : String := (row[i]?).getD ""

def exclusionTagPrefix : String := "exclude-node:"

def normalize (nodeId : String) : String := nodeId.trimAscii.toString.toLower

/-- Deduplicated, normalised node ids. Empty and whitespace entries are dropped. -/
def normalizeAll (nodeIds : Array String) : Array String :=
  nodeIds.foldl (init := #[]) fun acc raw =>
    let id := normalize raw
    if id.isEmpty || acc.contains id then acc else acc.push id

def exclusionsOfTags (tags : Array String) : Array String :=
  normalizeAll (tags.filterMap fun tag =>
    if tag.startsWith exclusionTagPrefix then some (tag.drop exclusionTagPrefix.length).toString else none)

/-- Nodes that host Core or are reserved for administration. Automatic placement
    never selects them; a caller allowed to use one names it explicitly. -/
def reserved (node : StaticRemoteNode) : Bool :=
  node.id == "sepolia" || node.id == "agent-core" || node.id == "orb-core" || node.id == "dgx-spark-admin" ||
  node.baseUrl.contains "10.88.0.1:" || node.baseUrl.endsWith "10.88.0.1" || node.baseUrl.contains "127.0.0.1" ||
  node.labels.contains "control-plane" || node.labels.contains "administration" || node.labels.contains "admin-only"

/-- A machine that reports `manual-only`, such as a laptop in use, is only used when it is named
    (`docs/REMOTE_NODES.md`). Both apps apply the same rule. -/
def optsOut (heartbeat : JVal) (configured : Array String) : Bool :=
  match heartbeat.fieldArr? "labels" with
  | some labels => labels.any (·.asStr? == some "manual-only")
  | none => configured.contains "manual-only"

structure Candidate where
  id : String
  reserved : Bool := false
  cordoned : Bool := false
  activeJobs : Nat := 0
  diskWord? : Option UInt64 := none
  codingReady? : Option Bool := none
  cliVersions : JVal := .obj #[]
  deriving Repr, BEq

def eligible (excluded : Array String) (c : Candidate) (planHarness? : Option String := none) : Bool :=
  !c.reserved && !c.cordoned && !excluded.contains (normalize c.id) &&
  ((c.diskWord?.getD 256) &&& 256) != 0 &&
  match planHarness? with
  | none => true
  | some h => OrbBin.GoogleAiPlan.cliVersionsSupportPlan h c.cliVersions

private def diskRank (c : Candidate) : Nat :=
  match c.diskWord? with
  | none => 1
  | some word => if (word &&& 512) != 0 then 2 else 0

/-- Only among eligible workers, prefer verified coding readiness when
    requested, then unknown, then failed. Keep the existing load order within
    each class. A preference never grants access or removes a fallback. -/
def choose (candidates : Array Candidate) (excluded : Array String)
    (planHarness? : Option String := none) (preferCoding : Bool := false) : Option String :=
  let allowed := candidates.filter (eligible excluded · planHarness?)
  let ranked := if preferCoding then
      if allowed.any (·.codingReady? == some true) then allowed.filter (·.codingReady? == some true)
      else if allowed.any (·.codingReady?.isNone) then allowed.filter (·.codingReady?.isNone)
      else allowed
    else allowed
  let best := ranked.foldl (init := (none : Option Candidate)) fun best c =>
    match best with
    | some b =>
      if c.activeJobs < b.activeJobs || (c.activeJobs == b.activeJobs && diskRank c < diskRank b)
      then some c else best
    | none => some c
  best.map (·.id)

/-- Exclusions declared on the mission or any ancestor. Bounded, so a corrupt
    parent cycle cannot loop. -/
def lineageExclusions (store : CoreStore) (missionId : String) : IO (Array String) := do
  let mut current := missionId.trimAscii.toString
  let mut found : Array String := #[]
  for _ in [0:16] do
    if current.isEmpty then break
    let .ok rows ← execParamQuery store.missionsDb
        "SELECT COALESCE(tags,'[]'), COALESCE(parent_mission_id,'') FROM missions WHERE id=?1;" #[current]
      | break
    if rows.size < 2 then break
    let tags := match OrbBin.Json.parse (cell rows[1]! 0) with
      | .ok (.arr items) => items.filterMap JVal.asStr?
      | _ => #[]
    found := found ++ exclusionsOfTags tags
    current := (cell rows[1]! 1).trimAscii.toString
  return normalizeAll found

private def lookupNodeCliVersions (reports hbCache : JVal) (nodeId : String) : JVal :=
  let norm := normalize nodeId
  let findObj (root : JVal) : Array (String × JVal) :=
    match root with
    | .obj entries =>
      match entries.find? (fun (k, _) => normalize k == norm) with
      | some (_, entry) =>
        match entry.field? "cli_versions" with
        | some (.obj kvs) => kvs
        | _ => #[]
      | none => #[]
    | _ => #[]
  let fromHb := findObj hbCache
  let fromRep := findObj reports
  let merged := fromHb.foldl (init := fromRep) fun acc (k, v) =>
    if acc.any (·.1 == k) then acc else acc.push (k, v)
  .obj merged

def candidates (store : CoreStore) (nodes : Array StaticRemoteNode) (diskGiB : UInt64 := 0) : IO (Array Candidate) := do
  let .ok hung ← execParamQuery store.missionsDb "SELECT node_id FROM node_api_hangs WHERE strikes>=2" #[] | return #[]
  let cordons := ((← loadPersistedNodeCordons store.rootDir) ++ (hung.extract 1 hung.size).map (fun r => cell r 0)).map normalize
  let canary ← NativeCanary.load
  let enrolled : Array String ← match ← execParamQuery store.missionsDb "SELECT node_id FROM native_owner_enrollments;" #[] with
    | .ok rows => pure ((rows.extract 1 rows.size).map (fun r => normalize (cell r 0)))
    | .error _ => pure #[]
  let .ok rows ← execParamQuery store.missionsDb
      ("SELECT j.node_id, COUNT(*), " ++
       "SUM(CASE WHEN j.state='submitting' THEN 0 ELSE COALESCE(NULLIF(m.reserved_disk_gib,0),2) END), " ++
       "SUM(CASE WHEN j.state='submitting' THEN COALESCE(NULLIF(m.reserved_disk_gib,0),2) ELSE 0 END) " ++
       "FROM remote_node_jobs j LEFT JOIN missions m ON m.id=j.mission_id WHERE j.state NOT IN " ++
       Orb.States.JobState.finishedSql ++ " GROUP BY j.node_id;") #[]
    | return #[]
  let load := rows.extract 1 rows.size
  let updateReports ← OrbCore.NodeRelease.loadNodeUpdateReports store.rootDir
  let hbCache ← loadNodeHeartbeatCache store.rootDir
  let now ← coreEpochSec
  return nodes.map fun node =>
    let row := (load.find? (fun row => normalize (cell row 0) == normalize node.id)).getD #[]
    let count := fun i => ((cell row i).toNat?).getD 0
    let entry := hbCache.fieldOrNull node.id
    let hint := NodeLiveness.cachedDiskAdmission? entry now diskGiB (count 2) (count 3)
    -- A known worker with an expired sample must report again before
    -- automatic selection. Older workers with no disk metrics keep legacy behavior.
    let diskWord? := if (entry.field? "disk_sample").isSome && hint.isNone then some 0 else hint
    {
      id := node.id
      reserved := node.dedicatedOwner?.isSome || canary.reserves node.id || enrolled.contains (normalize node.id) || reserved node || optsOut entry node.labels
      cordoned := cordons.contains (normalize node.id)
      activeJobs := count 1
      cliVersions := lookupNodeCliVersions updateReports hbCache node.id
      diskWord? := diskWord?
      codingReady? := (OrbBin.CodingHealth.project (entry.fieldOrNull "coding_identity") now).fieldBool? "ready"
    }

inductive Decision where
  /-- No static fleet is configured: nothing to choose from. -/
  | noFleet
  /-- A fleet exists but every node is excluded, cordoned or reserved. -/
  | noneEligible
  | node (id : String)
  deriving Repr, BEq

def decide (store : CoreStore) (excluded : Array String)
    (planHarness? : Option String := none) (diskGiB : UInt64 := 0) (tags : Array String := #[]) : IO Decision := do
  let (enabled, nodes) ← loadStaticRemoteNodes
  if !enabled || nodes.isEmpty then return .noFleet
  match choose (← candidates store nodes diskGiB) (normalizeAll excluded) planHarness? (tags.contains "prefer-coding-identity") with
  | some id => return .node id
  | none => return .noneEligible

end OrbCore.AutoPlacement
