import Std.Data.HashMap
import Std.Data.HashSet
import Orb.Kernel
import Orb.Scroll
import Orb.Stream
import Orb.Transcript
import LeanUI.Defs
import LeanUI.Kernel
import LeanUI.Style
import LeanUI.Layout
import LeanUI.Scene
import LeanUI.Widgets.VirtualList
import LeanUI.Widgets.RichText
import LeanUI.Widgets.DiffViewer
import LeanUI.Widgets.MermaidSvg
import LeanUI.Widgets.Overlays
import LeanUI.Widgets.Composer
/-!
# OrbDesktop.State — Pure Orb Desktop Shell State Model & Cross-Client Contracts (`0` FFI)

Implements the pure `OrbDesktop` state model (zero FFI, zero IO, kernel-verified),
composing directly with `Orb.Kernel`, `Orb.Scroll`, `Orb.Stream`, `Orb.Transcript`,
`OrbClient.Reducers`, and `OrbLocald.NativeChrome` and driving all 9 canonical Orb Desktop
screens across Dark/Light themes and `1.0x`/`2.0x` HiDPI scale factors.
-/
namespace OrbDesktop

open LeanUI
open LeanUI.Widgets

/-- The 9 canonical Orb Desktop screens for the `9 × 2 themes × 2 scales = 36` golden suite. -/
inductive ScreenId where
  | controlEmpty        -- `01_control_empty` (`/?screen=control`)
  | controlPopulated    -- `02_control_populated` (`/?screen=control&fixture=populated`)
  | missionTranscript   -- `03_mission_transcript` (`/?screen=mission&id=m-active`)
  | missionSplitDiff    -- `04_mission_split_diff` (`/?screen=mission&id=m-diff&mode=split`)
  | machinesFleet       -- `05_machines_fleet` (`/?screen=machines`)
  | cloud
  | resources
  | inbox               -- authenticated unread responses
  | inference           -- authenticated provider accounts
  | settingsGeneral     -- `06_settings_general` (`/?screen=settings&tab=general`)
  | searchDialog        -- `07_search_dialog` (`/?screen=control&modal=search`)
  | newMissionDialog    -- `08_new_mission_dialog` (`/?screen=control&modal=new-mission`)
  | toastNotifications  -- `09_toast_notifications` (`/?screen=control&fixture=toasts`)
  deriving DecidableEq, Repr, Inhabited

namespace ScreenId

/-- All 9 canonical screens in deterministic golden order. -/
def all : List ScreenId :=
  [ .controlEmpty
  , .controlPopulated
  , .missionTranscript
  , .missionSplitDiff
  , .machinesFleet
  , .settingsGeneral
  , .searchDialog
  , .newMissionDialog
  , .toastNotifications
  ]

/-- Canonical `<screen>` file stem (`01_control_empty` .. `09_toast_notifications`). -/
def fileStem : ScreenId → String
  | .controlEmpty       => "01_control_empty"
  | .controlPopulated   => "02_control_populated"
  | .missionTranscript  => "03_mission_transcript"
  | .missionSplitDiff   => "04_mission_split_diff"
  | .machinesFleet      => "05_machines_fleet"
  | .inbox              => "live-inbox"
  | .cloud              => "cloud-agent"
  | .resources          => "resources"
  | .inference          => "inference"
  | .settingsGeneral    => "06_settings_general"
  | .searchDialog       => "07_search_dialog"
  | .newMissionDialog   => "08_new_mission_dialog"
  | .toastNotifications => "09_toast_notifications"

/-- Short W0 alias name (`inbox`, `transcript`, `streaming`, `diff`, `math-mermaid`, `search`, `settings`, `approvals`, `side-question`). -/
def w0Alias : ScreenId → String
  | .controlEmpty       => "inbox"
  | .controlPopulated   => "approvals"
  | .missionTranscript  => "transcript"
  | .missionSplitDiff   => "diff"
  | .machinesFleet      => "streaming"
  | .inbox              => "live-inbox"
  | .cloud              => "cloud-agent"
  | .resources          => "resources"
  | .inference          => "providers"
  | .settingsGeneral    => "settings"
  | .searchDialog       => "search"
  | .newMissionDialog   => "math-mermaid"
  | .toastNotifications => "side-question"

/-- Canonical URL route corresponding to each screen. -/
def routeQuery : ScreenId → String
  | .controlEmpty       => "/?screen=control"
  | .controlPopulated   => "/?screen=control&fixture=populated"
  | .missionTranscript  => "/?screen=mission&id=m-active"
  | .missionSplitDiff   => "/?screen=mission&id=m-diff&mode=split"
  | .machinesFleet      => "/?screen=machines"
  | .inbox              => "/?screen=inbox"
  | .cloud              => "/?screen=cloud-agent"
  | .resources          => "/?screen=resources"
  | .inference          => "/?screen=inference"
  | .settingsGeneral    => "/?screen=settings&tab=general"
  | .searchDialog       => "/?screen=control&modal=search"
  | .newMissionDialog   => "/?screen=control&modal=new-mission"
  | .toastNotifications => "/?screen=control&fixture=toasts"

/-- Human-readable header breadcrumb title for each screen. -/
def headerTitle : ScreenId → String
  | .controlEmpty       => "New Agent"
  | .controlPopulated   => "New Agent"
  | .missionTranscript  => "Long mission"
  | .missionSplitDiff   => "Long mission"
  | .machinesFleet      => "Machines"
  | .inbox              => "Inbox"
  | .cloud              => "Cloud agent"
  | .resources          => "Resources"
  | .inference          => "Inference"
  | .settingsGeneral    => "Settings"
  | .searchDialog       => "New Agent"
  | .newMissionDialog   => "New Agent"
  | .toastNotifications => "New Agent"

/-- Parse a screen identifier or route query into a `ScreenId`. -/
def parse? (s : String) : Option ScreenId :=
  match s with
  | "cloud-agent" | "/?screen=cloud-agent" => some .cloud
  | "resources" | "/?screen=resources" => some .resources
  | "01_control_empty"       | "control_empty"       | "inbox"         | "/?screen=control" => some .controlEmpty
  | "02_control_populated"   | "control_populated"   | "approvals"     | "/?screen=control&fixture=populated" => some .controlPopulated
  | "03_mission_transcript"  | "mission_transcript"  | "transcript"    | "/?screen=mission&id=m-active" => some .missionTranscript
  | "04_mission_split_diff"  | "mission_split_diff"  | "diff"          | "/?screen=mission&id=m-diff&mode=split" => some .missionSplitDiff
  | "05_machines_fleet"      | "machines_fleet"      | "machines"      | "streaming" | "/?screen=machines" => some .machinesFleet
  | "06_settings_general"    | "settings_general"    | "settings"      | "/?screen=settings&tab=general" => some .settingsGeneral
  | "07_search_dialog"       | "search_dialog"       | "search"        | "/?screen=control&modal=search" => some .searchDialog
  | "08_new_mission_dialog"  | "new_mission_dialog"  | "new-mission"   | "math-mermaid" | "/?screen=control&modal=new-mission" => some .newMissionDialog
  | "09_toast_notifications" | "toast_notifications" | "toasts"        | "side-question" | "/?screen=control&fixture=toasts" => some .toastNotifications
  | _ => none

/-- Golden filename `<screen>_<theme>_<scale>.png`, e.g. `01_control_empty_dark_1x.png`. -/
def goldenFileName (scr : ScreenId) (isDark : Bool) (scale120 : Nat) : String :=
  let th := if isDark then "dark" else "light"
  let sc := if scale120 >= 240 then "2x" else "1x"
  s!"{scr.fileStem}_{th}_{sc}.png"

end ScreenId

/-! ## 1. Pure Orb Contracts (`Orb.Scroll`, `Orb.Stream`, `Orb.Transcript`, `OrbClient.Reducers`) -/

/-- Conversation scroll policy state mirroring `Orb.Scroll.State`. -/
structure ScrollPolicyState where
  pinned : Bool := true
  topSub : SubPx := 0
  deriving DecidableEq, Repr, Inhabited

namespace ScrollPolicyState

/-- Within 24 logical px of the bottom, downward reader scroll re-pins to bottom (`Orb.Scroll.near`). -/
@[inline] def nearBottomSub : SubPx := pxToSub Orb.Scroll.near.toNat

/-- Convert `ScrollPolicyState` to `Orb.Scroll.State` in integer logical pixels. -/
@[inline] def toOrbScrollState (s : ScrollPolicyState) : Orb.Scroll.State :=
  { pinned := s.pinned, top := Int.ofNat (s.topSub / subPerPx) }

/-- Apply a layout height update while preserving pinned follow or anchor offset (`Orb.Scroll.layout`). -/
def onLayout (s : ScrollPolicyState) (contentSub viewportSub : SubPx) : ScrollPolicyState :=
  let lim := scrollLimit contentSub viewportSub
  if s.pinned then
    { pinned := true, topSub := lim }
  else
    { pinned := false, topSub := clampScrollOffset contentSub viewportSub s.topSub }

/-- Apply an explicit user scroll target offset in `SubPx` (e.g. scrollbar drag / track jump),
    matching `Orb.Scroll.userScroll` (`gap < near`). Stationary presses or horizontal jitter
    (`nextTop == s.topSub && nextTop < lim`) leave pinning unchanged. -/
def onUserScrollTo (s : ScrollPolicyState) (contentSub viewportSub targetTopSub : SubPx) : ScrollPolicyState :=
  let lim := scrollLimit contentSub viewportSub
  let nextTop := min lim targetTopSub
  if nextTop < s.topSub then
    { pinned := false, topSub := nextTop }
  else if nextTop == s.topSub && nextTop < lim then
    s
  else if lim - nextTop < nearBottomSub then
    { pinned := true, topSub := nextTop }
  else
    { s with topSub := nextTop }

/-- Apply reader scroll delta in `SubPx`, matching `Orb.Scroll.userScroll` (`gap < near`). -/
def onUserScroll (s : ScrollPolicyState) (contentSub viewportSub : SubPx) (deltaY : Int) : ScrollPolicyState :=
  s.onUserScrollTo contentSub viewportSub (scrollStep contentSub viewportSub s.topSub deltaY)

/-- Apply a scroll event in `SubPx`, matching `Orb.Scroll.scrollEvent`:
    passive geometry updates (`intent = false, resized = true`) never change `pinned`. -/
def onScrollEvent (s : ScrollPolicyState) (intent resized : Bool)
    (contentSub viewportSub topSub' : SubPx) : ScrollPolicyState :=
  let t := clampScrollOffset contentSub viewportSub topSub'
  let lim := scrollLimit contentSub viewportSub
  if intent then
    if t < s.topSub then { pinned := false, topSub := t }
    else if lim - min lim t < nearBottomSub then { pinned := true, topSub := t }
    else { s with topSub := t }
  else
    if !resized && s.pinned && t < s.topSub && nearBottomSub ≤ lim - min lim t then
      { pinned := false, topSub := t }
    else
      { s with topSub := t }

/-- Jump to latest (e.g. on Send), matching `Orb.Scroll.jump`. -/
def onJump (s : ScrollPolicyState) (contentSub viewportSub : SubPx) : ScrollPolicyState :=
  { s with pinned := true, topSub := scrollLimit contentSub viewportSub }

/-- Mark pinned so the next layout pass settles at the bottom (`Orb.Scroll.jump`). -/
@[inline] def pinBottom (s : ScrollPolicyState) : ScrollPolicyState :=
  { s with pinned := true }

end ScrollPolicyState

/-- Streaming delta coalescer wrapping `Orb.Stream.Coalescer`. -/
abbrev StreamCoalescer := Orb.Stream.Coalescer String

instance : Inhabited StreamCoalescer := ⟨Orb.Stream.Coalescer.empty⟩

namespace StreamCoalescer

@[inline] def pushDelta (c : StreamCoalescer) (delta : String) : StreamCoalescer :=
  if delta.isEmpty then c else Orb.Stream.push c [delta]

@[inline] def flushFrame (c : StreamCoalescer) : StreamCoalescer :=
  Orb.Stream.frame c

end StreamCoalescer

/-- Injective turn-key allocator delegating directly to `Orb.Transcript.TurnKey` and `Orb.Transcript.allocTurnKeys`. -/
abbrev TranscriptTurnKey := Orb.Transcript.TurnKey

instance : Inhabited TranscriptTurnKey := ⟨{ tag := 0, item := 0, gen := 0 }⟩

@[inline] def allocTranscriptTurnKeys (cs : List Orb.Transcript.CandidateKey) : List TranscriptTurnKey :=
  Orb.Transcript.allocTurnKeys cs

/-- Monotonic client sync cursor mirroring `OrbClient.Reducers.SyncCursorState`. -/
structure SyncCursorState where
  epoch : UInt64 := 1
  seq : UInt64 := 42
  deriving DecidableEq, Repr, Inhabited

namespace SyncCursorState

/-- Advance `(epoch, seq)` iff incoming frame is valid, authenticated, and strictly newer in `epoch` or `seq`. -/
@[inline] def step (cur : SyncCursorState) (inEpoch inSeq : UInt64) (valid authOk : Bool) :
    Bool × SyncCursorState :=
  if valid && authOk && (inEpoch > cur.epoch || (inEpoch == cur.epoch && inSeq > cur.seq)) then
    (true, { epoch := inEpoch, seq := inSeq })
  else
    (false, cur)

end SyncCursorState

/-! ## 2. Orb Desktop Domain Models (Sidebar, Missions, Fleet, Settings, Modals, Toasts) -/

/-- Sidebar navigation row mirroring `OrbLocald.NativeChrome.SidebarRow`. -/
structure ChromeSidebarRow where
  widgetId : WidgetId
  rowId : String
  kind : String         -- `"nav"`, `"section"`, `"project"`, `"mission"`, `"footer"`
  depth : Nat := 0
  title : String
  subtitle : String := ""
  iconColor : Option Color := none
  status : String := "" -- `"running"`, `"completed"`, `"attention"`, `""`
  archiveOnly : Bool := false
  shortcut : String := ""
  badge : Nat := 0
  selected : Bool := false
  attention : Bool := false
  deriving DecidableEq, Repr, Inhabited

/-- Summary card for a mission in the Control Center (`02_control_populated`). -/
structure MissionSummaryCard where
  widgetId : WidgetId
  missionId : String
  title : String
  project : String
  track : String
  model : String
  backend : String := ""
  machine : String := ""
  effort : String := ""
  permissionMode : String := ""
  status : String       -- `"running"`, `"awaiting_approval"`, `"completed"`
  updatedLabel : String
  summaryText : String
  folder : String := ""
  parentMissionId : String := ""
  callbackParentMissionId : String := ""
  forkSource : String := ""
  supersededBy : String := ""
  archiveTag : Bool := false
  deriving DecidableEq, Repr, Inhabited

/-- Managed VM or static compute node entry for `05_machines_fleet`. -/
structure FleetMachineCard where
  widgetId : WidgetId
  machineId : String
  name : String
  roleLabel : String
  cpuRamSpec : String
  state : String        -- `"running"`, `"ready"`, `"provisioning"`
  ttlLabel : String
  costLabel : String
  activeMissions : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Active modal overlay state on the Orb Desktop shell. -/
inductive ActiveModal where
  | none
  | searchPalette (spec : SearchDialogSpec)
  | newMission (dialog : DialogSpec) (titleField : FieldSpec) (repoField : FieldSpec) (modelSelect : SelectSpec)
  deriving DecidableEq, Repr, Inhabited

def rosterViewportId : WidgetId := 980
def transcriptViewportId : WidgetId := 981
def fleetViewportId : WidgetId := 982
def loadOlderTurnsId : WidgetId := 975

/-- Height of the top "Load older turns" banner row in `SubPx`. -/
@[inline] def transcriptHistoryBannerHeightSub : SubPx := pxToSub 34
/-- Vertical gap between transcript column rows in `SubPx`. -/
@[inline] def transcriptColumnGapSub : SubPx := pxToSub 23
/-- Distance from the top of the transcript at which upward scroll fetches older history. -/
@[inline] def transcriptNearTopSub : SubPx := pxToSub 180

/-- Classification of a persisted turn for cross-page canonical deduplication. -/
inductive HistoryTurnKind where
  | other
  | plainAssistant
  | unmatchedCanonical
  deriving Repr, Inhabited, BEq, DecidableEq

/-- One page of persisted transcript turns (`(eventId, displayText)` oldest-first) plus paging state. -/
structure HistoryBatch where
  turns : List (String × String)
  turnKinds : List HistoryTurnKind := []
  hasMore : Bool := false
  nextCursor : Option Int := none
  deriving Repr, Inhabited, BEq

-- Dedicated non-colliding widget IDs for chrome toolbar, side panels, diff, machines, settings, and search controls.
-- Kept in `351..357` so they never collide with `referenceSidebarRows` (`120..122`) or `LeanUI.Canary` (`301..303`).
def sidebarSearchId : WidgetId := 351
def sidebarBackId : WidgetId := 352
def sidebarForwardId : WidgetId := 353
def sidePanelDiffId : WidgetId := 354
def sidePanelFilesId : WidgetId := 355
def sidePanelChatId : WidgetId := 356
def sidePanelCloseId : WidgetId := 357

def diffRefId : WidgetId := 401
def diffUnifiedId : WidgetId := 402
def diffSplitId : WidgetId := 403
def diffRefreshId : WidgetId := 404
def diffFileChipId : WidgetId := 405
def splitHeaderExpandId : WidgetId := 410
def splitHeaderSplitId : WidgetId := 411
def splitHeaderSidebarId : WidgetId := 412
def splitHeaderSearchId : WidgetId := 413
def splitHeaderFilesTabId : WidgetId := 414
def splitHeaderChangesTabId : WidgetId := 415
def splitHeaderRefreshId : WidgetId := 416
def splitHeaderCloseId : WidgetId := 417

def fleetLocalId : WidgetId := 501
def fleetCoreId : WidgetId := 502
def fleetPrimaryId : WidgetId := 503
def fleetLargeAId : WidgetId := 504
def fleetDefaultBId : WidgetId := 505
def fleetSoftwareId : WidgetId := 506
def fleetCopyKeyId : WidgetId := 507
def liveMachineWidgetId (index : Nat) : WidgetId := 500000 + index

def settingsTabAccountId : WidgetId := 601
def settingsTabUsersId : WidgetId := 602
def settingsTabTelemetryId : WidgetId := 603
def settingsApiUrlId : WidgetId := 604
def settingsDisconnectId : WidgetId := 605
def settingsConnectGhId : WidgetId := 606
def settingsRefreshCloudId : WidgetId := 607
def settingsThemeId : WidgetId := 608
def settingsSyncId : WidgetId := 609

def searchClearId : WidgetId := 706
def searchEscId : WidgetId := 707
def searchOpenId : WidgetId := 708
def searchBackdropId : WidgetId := 709
def searchTabAllId : WidgetId := 731
def searchTabUserId : WidgetId := 732
def searchTabAssistantId : WidgetId := 733
def searchTabTitlesId : WidgetId := 734
def searchTabToolsId : WidgetId := 735
def searchProjectFilterId : WidgetId := 741
def searchTimeFilterId : WidgetId := 742
def searchSortOrderId : WidgetId := 743
def searchDialogCardId : WidgetId := 744
def liveSearchResultBaseId : WidgetId := 10000
def liveSearchResultWidgetId (index : Nat) : WidgetId := liveSearchResultBaseId + index

/-- Navigation history entry pairing `ScreenId` with optional selected `missionId`. -/
structure NavEntry where
  screen : ScreenId
  missionId : Option String := none
  deriving DecidableEq, Repr, Inhabited

structure LaunchSettings where
  machine : String := ""
  backend : String := ""
  model : String := ""
  effort : String := ""
  permission : String := "supervised"
  deriving Repr, Inhabited, BEq

structure CatalogModel where
  backend : String
  harnessName : String
  model : String
  modelName : String
  deriving Repr, Inhabited, BEq

inductive SettingField where
  | machine | backend | model | effort | permission
  deriving Repr, Inhabited, BEq

structure ProviderAccount where
  id : String
  name : String
  category : String
  userEnabled : Bool
  globallyEnabled : Bool
  providerType : String := ""
  healthState : String := ""
  cooldownSecs : Nat := 0
  healthDetail : String := ""
  deriving BEq, Repr, Inhabited

structure RoutingChainSummary where
  id : String
  name : String
  isDefault : Bool := false
  entriesSummary : String := ""
  deriving BEq, Repr, Inhabited

def inferenceTabAccountsId : WidgetId := 5999996
def inferenceTabChainsId : WidgetId := 5999997
def providersBackId : WidgetId := 5999998
def providersRetryId : WidgetId := 5999999
def providerWidgetId (index : Nat) : WidgetId := 6000000 + index
def providerMoveUpId (index : Nat) : WidgetId := 6500000 + index
def providerMoveDownId (index : Nat) : WidgetId := 6750000 + index
def providerSettingsId (index : Nat) : WidgetId := 7000000 + index
def providerClearHealthId (index : Nat) : WidgetId := 7500000 + index
def providerRouteId (index : Nat) : WidgetId := 8000000 + index
def routingChainDefaultId (index : Nat) : WidgetId := 8500000 + index

def resourceLensAllId : WidgetId := 948
def resourceLensInferenceId : WidgetId := 949
def resourceLensComputeId : WidgetId := 954

/-- Compute the reordered IDs of `account`'s provider group when moving it by `delta` (`-1` or `1`),
    mirroring `moveAccount` in `orb/src/accountOrder.ts`. -/
def moveProviderPeerIds (accounts : List ProviderAccount) (account : ProviderAccount) (moveUp : Bool) : Option (List String) := Id.run do
  let peers := accounts.filter (·.providerType == account.providerType) |>.map (·.id)
  let some idx := peers.findIdx? (· == account.id) | return none
  if moveUp then
    if idx == 0 then return none
    let before := peers.take (idx - 1)
    let prev := peers[idx - 1]!
    let after := peers.drop (idx + 1)
    return some (before ++ [account.id, prev] ++ after)
  else
    if idx + 1 >= peers.length then return none
    let before := peers.take idx
    let next := peers[idx + 1]!
    let after := peers.drop (idx + 2)
    return some (before ++ [next, account.id] ++ after)

structure AccountRouteOption where
  action : String
  value : String
  title : String
  detail : String
  deriving BEq, Repr, Inhabited

structure AccountRoutePage where
  account : ProviderAccount
  previousTop : SubPx := 0
  options : Option (List AccountRouteOption) := none
  pending : Option AccountRouteOption := none
  polling : Bool := false
  failed : Bool := false
  deriving BEq, Repr, Inhabited

def resourceRanges := ["30m", "1h", "6h", "24h", "7d"]

structure ResourceRow where
  mission : String
  title : String
  usage : String
  deriving BEq, Repr, Inhabited

structure ResourceFlowLink where
  lens : String
  source : String
  target : String
  value : String
  degraded : Bool := false
  deriving BEq, Repr, Inhabited

structure ResourceSummary where
  throttled429 : Nat := 0
  bTokPerH : String := "0"
  activeVcpu : String := "0"
  totalVcpu : String := "0"
  deriving BEq, Repr, Inhabited

def filterResourceRowsByLens (rows : List ResourceRow) (lens : String) : List ResourceRow :=
  if lens == "inference" then
    rows.filter fun r => r.title.startsWith "Inference ·" || r.title.startsWith "Mission ·"
  else if lens == "compute" then
    rows.filter fun r => r.title.startsWith "Compute ·" || r.title.startsWith "Mission ·"
  else rows

structure InboxItem where
  mission : String
  stamp : Nat
  version : Nat
  card : MissionSummaryCard := default
  deriving BEq, Repr, Inhabited

inductive LiveWrite where
  | cloudCreate (provider account project prompt attempt : String)
  | cloudSend (mission text attempt : String)
  | cloudCancel (mission : String)
  | inboxRead (item : InboxItem) (openItem : Bool)
  | providerPreference (account : String) (enabled : Bool)
  | providerReorder (ids : List String)
  | providerClearHealth (account : String)
  | chainSetDefault (chainId : String)
  | create
  | send (mission text : String)
  | stop (mission : String)
  | archive (mission : String)
  | restore (mission : String)
  | rename (mission title : String)
  | move (mission project : String)
  | copyId (mission : String)
  | bulk (action : String) (missions : List String) (project : String)
  | settings (mission : String) (field : SettingField) (values : LaunchSettings)
  deriving Repr, Inhabited, BEq

inductive MissionMenuPage where
  | actions | destinations | draftProject | draftDirectory | rename | settings | confirmDelete | picker (field : SettingField)
  deriving BEq, Repr, Inhabited

structure MissionMenu where
  mission : String
  x : Int
  y : Int
  trigger : Nat := 0
  targets : List String := []
  mixed : Bool := false
  nativeCatalogResult : Option Bool := none
  page : MissionMenuPage := .actions
  first : Nat := 0
  highlighted : Nat := 0
  draft : ComposerBuffer := {}
  browsePath : String := ""
  directoryRows : Option (List (String × String)) := none
  listingFailed : Bool := false
  deriving Repr, Inhabited

inductive VoicePhase where
  | idle | recording | finishing | choosing
  deriving BEq, Repr, Inhabited

def voiceLanguageId : Nat := 747
def voiceButtonId : Nat := 745
def voiceCancelId : Nat := 746

inductive ConnectionIssue where
  | unavailable | missing | signin | denied | invalid
  deriving BEq, Repr, Inhabited

def ConnectionIssue.code : ConnectionIssue → String
  | .unavailable => "unavailable"
  | .missing => "missing"
  | .signin => "signin"
  | .denied => "denied"
  | .invalid => "invalid"

def ConnectionIssue.title : ConnectionIssue → String
  | .unavailable => "Core unavailable"
  | .missing => "Connect to Core"
  | .signin => "Sign in to Core"
  | .denied => "Access denied"
  | .invalid => "Invalid saved connection"

def ConnectionIssue.hint : ConnectionIssue → String
  | .unavailable => "Retrying the connection to Core…"
  | .missing => "Open Orb Settings → Account to connect."
  | .signin | .invalid => "Reconnect in Orb Settings → Account."
  | .denied => "Check your account’s access to this Core."

/-- Complete single-owner pure state of the Orb Desktop shell. -/
structure DesktopState where
  voiceLanguage : String := ""
  voicePicker : Bool := false
  voiceAvailable : Bool := false
  voiceBinding : String := ""
  voiceGeneration : Nat := 0
  voicePhase : VoicePhase := .idle
  screen : ScreenId := .missionTranscript
  theme : Theme := orbDarkTheme
  scale120 : Nat := 120
  scroll : ScrollPolicyState := {}
  sidebarHidden : Bool := false
  rosterTopSub : SubPx := 0
  fleetTopSub : SubPx := 0
  stream : StreamCoalescer := Orb.Stream.Coalescer.empty
  /-- Completed live turns of the open mission, oldest first. `applyLiveText` is the single
  owner: an empty replacement frame (turn boundary) moves the finished turn here. -/
  liveTurns : List String := []
  /-- Seen event/row IDs of persisted turns in `liveTurns`, for cross-page deduplication. -/
  liveTurnIds : List String := []
  /-- Texts of loaded `assistant_message_canonical` turns that have not yet claimed an
      earlier plain `assistant_message` across a page boundary. -/
  unmatchedCanonicalTexts : List String := []
  /-- Number of leading turns in `liveTurns` backed by persisted Core history (excluding
      in-flight turns appended locally by `applyLiveText`). -/
  livePersistedCount : Nat := 0
  /-- Whether Core advertised older transcript history before the current `liveTurns` window. -/
  historyHasMore : Bool := false
  /-- Exclusive `before_seq` cursor for the next on-demand older transcript page. -/
  historyNextCursor : Option Int := none
  /-- True while an on-demand older-history page request is pending or in flight. -/
  historyLoading : Bool := false
  /-- True when the most recent on-demand older-history page fetch failed transiently. -/
  historyLoadError : Bool := false
  liveData : Bool := false
  initialRosterPending : Bool := false
  connectionIssue : ConnectionIssue := .unavailable
  accountEndpoint : String := ""
  accountUsername : String := ""
  openAccountForm : Bool := false
  connectionBinding : String := ""
  writeRequest : Option LiveWrite := none
  /-- Key and exact submitted draft until Core confirms it, scoped to this selection. -/
  unconfirmedSend : Option (String × String) := none
  writeError : String := ""
  missionMenu : Option MissionMenu := none
  draftSettings : LaunchSettings := {}
  draftProject : String := ""
  nativeHarnessAvailable : Bool := false
  nativeCatalog : Option (String × List CatalogModel) := none
  draftDirectory : String := ""
  catalog : List CatalogModel := []
  catalogLoading : Bool := false
  catalogRevision : Nat := 0
  providers : Option (List ProviderAccount) := none
  providerReadFailed : Bool := false
  providerCanAdmin : Bool := false
  routingChains : List RoutingChainSummary := []
  inferenceTab : String := "accounts"
  accountRoutePage : Option AccountRoutePage := none
  projectMemberships : List (String × List String) := []
  expandedProjects : List String := []
  expandedMissions : List String := []
  archivesOpen : Bool := false
  multiRows : List String := []
  selectionAnchor : Option String := none
  heldSelectionKeys : List UInt32 := []
  openMission : Option String := none
  syncCursor : SyncCursorState := {}
  badgePhase : Nat := 0
  sidebarRows : List ChromeSidebarRow := []
  cloudMission : String := ""
  cloudLines : Option (List String) := none
  cloudAccounts : List (String × String × String) := []
  cloudAccountIndex : Nat := 0
  cloudProject : String := ""
  cloudActions : List String := []
  cloudDraft : ComposerBuffer := {}
  cloudAttempt : String := ""
  cloudFailed : Bool := false
  cloudPage : Nat := 0
  resourceRows : Option (List ResourceRow) := none
  resourceFlows : List ResourceFlowLink := []
  resourceSummary : Option ResourceSummary := none
  resourceLens : String := "all"
  resourceFailed : Bool := false
  resourcePage : Nat := 0
  resourceRange : String := "6h"
  inboxItems : List InboxItem := []
  inboxAvailable : Bool := false
  inboxEnabled : Bool := true
  inboxIndex : Nat := 0
  missionCards : List MissionSummaryCard := []
  fleetMachines : List FleetMachineCard := []
  launchMachines : Option (List (String × String)) := none
  launchMachinesFailed : Bool := false
  toasts : List ToastSpec := []
  modal : ActiveModal := .none
  composer : ComposerBuffer := {}
  /-- A pointer grab cannot transfer to a different editor after navigation. -/
  composerDragOwner : Option (ScreenId × Option String × String) := none
  /-- Mission actions exposed by the native interaction layer. -/
  missionCreated : Bool := false
  messageSent : Bool := false
  missionStopped : Bool := false
  missionArchived : Bool := false
  sidePanelOpen : Bool := false
  sidePanelTab : String := "diff"
  diffMode : String := "split"
  diffRef : String := "Working tree vs HEAD"
  diffRefreshCount : Nat := 0
  diffSelectedFile : Nat := 0
  selectedMachineId : String := ""
  paintedFleetMachineIds : Array String := #[]
  pressedFleetMachine : Option (Nat × String) := none
  copiedPalomaKey : Bool := false
  settingsTab : String := "Account"
  settingsSection : String := ""
  settingsApiUrl : ComposerBuffer := { text := "http://127.0.0.1:14470", cursorOffset := 22 }
  settingsSyncMode : String := "Auto"
  settingsActionNote : String := ""
  searchFilterTab : String := "All"
  searchProjectFilter : String := "All projects"
  searchTimeFilter : String := "Any time"
  searchSortOrder : String := "Relevance"
  searchBuffer : ComposerBuffer := { text := "mission", cursorOffset := 7 }
  navHistory : List NavEntry := []
  navForward : List NavEntry := []
  attachCount : Nat := 0
  scrolledManually : Bool := false
  /-- Monotonic counter bumped whenever a logical composer session resets (Create, Send,
      mission switch, `Ctrl+N`, Cloud send) so Wayland `zwp_text_input_v3` cycles disable/enable
      even when the focused widget keeps the same `EntityId` (`1`). -/
  imeResetGen : Nat := 0
  imeCursorHidden : Bool := false
  deriving Repr, Inhabited

def settingsFooter : ChromeSidebarRow :=
  { widgetId := 103, rowId := "nav:settings", kind := "footer", title := "Settings" }

def accountFormId : Nat := 972

/-- A failed bootstrap or invalidated identity must not fall back to golden fixtures. -/
def DesktopState.liveUnavailable (isDark := true) (scale120 := 120) : DesktopState :=
  { liveData := true, sidebarRows := [settingsFooter], screen := .controlEmpty, theme := if isDark then orbDarkTheme else orbLightTheme
    scale120, syncCursor := { epoch := 0, seq := 0 } }

def DesktopState.selectedCard (st : DesktopState) : Option MissionSummaryCard :=
  st.openMission.bind fun mid => st.missionCards.find? (·.missionId == mid)

def DesktopState.hasLiveConnection (st : DesktopState) : Bool := st.liveData && !st.connectionBinding.isEmpty

def DesktopState.currentInboxItem (st : DesktopState) : Option InboxItem :=
  st.inboxItems[min st.inboxIndex (st.inboxItems.length - 1)]?

def DesktopState.headerTitle (st : DesktopState) : String :=
  if st.initialRosterPending then "Connecting to Core…"
  else if st.liveData && !st.hasLiveConnection then st.connectionIssue.title
  else if (st.screen == .controlEmpty || st.screen == .controlPopulated) && st.openMission.isNone && !st.draftProject.isEmpty then
    ((st.sidebarRows.find? (·.rowId == "project:" ++ st.draftProject)).map (·.title)).getD st.draftProject
  else if !st.liveData && (st.screen == .missionTranscript || st.screen == .missionSplitDiff) then
    match st.openMission with
    | some "m:80" => "Mission 80 doing some work"
    | some "m:60" => "Mission 60 doing some work"
    | some "m:40" => "Mission 40 doing some work"
    | some "m:20" => "Mission 20 doing some work"
    | _ => (st.selectedCard.map (·.title)).getD st.screen.headerTitle
  else (st.selectedCard.map (·.title)).getD st.screen.headerTitle

def MissionSummaryCard.isArchived (card : MissionSummaryCard) : Bool :=
  card.archiveTag || card.status == "acknowledged"

def restoredExecutionStatus (status : String) : String :=
  if status == "acknowledged" then "paused" else status

def MissionSummaryCard.isRunning (card : MissionSummaryCard) : Bool :=
  card.status == "active" || card.status == "running"

def DesktopState.openCloud (st : DesktopState) (mission : String) : DesktopState :=
  { st with screen := .cloud, composerDragOwner := none, cloudMission := mission, cloudLines := none, cloudFailed := false,
            cloudPage := 0, cloudActions := [], cloudDraft := {}, cloudAttempt := "", cloudProject := "", writeError := "",
            imeResetGen := st.imeResetGen + 1, imeCursorHidden := false }

def DesktopState.voiceDraft (st : DesktopState) : Bool :=
  st.hasLiveConnection && st.openMission.isNone && st.writeRequest.isNone &&
    (st.screen == .controlEmpty || st.screen == .controlPopulated)

structure ImeCaret where
  scalar : Option Nat := none
  hidden : Bool := false
  deriving Repr, Inhabited, BEq

def ImeCaret.shouldHide (text : String) (cb ce : Int) : Bool :=
  !text.isEmpty && cb < 0 && ce < 0

def ImeCaret.fromBytes (text : String) (cursorBegin cursorEnd : Int) : ImeCaret := Id.run do
  if text.isEmpty then return {}
  if shouldHide text cursorBegin cursorEnd then return { hidden := true }
  let mut remaining := (if cursorBegin < 0 then cursorEnd else cursorBegin).toNat
  let mut offset := 0
  for ch in text.toList do
    if remaining < ch.utf8Size then break
    remaining := remaining - ch.utf8Size
    offset := offset + 1
  return { scalar := some offset }

def ImeCaret.offset (caret : ImeCaret) (text : String) : Nat :=
  min text.length (caret.scalar.getD text.length)

def deleteImeSurrounding (text : String) (cursor before after : Nat) : ComposerBuffer :=
  let buf : ComposerBuffer := { text, cursorOffset := cursor }
  buf.applyImeBatch before after "" ""

def editorCaretPos (buf : ComposerBuffer) : Nat :=
  let len := buf.imePreeditText.length
  ComposerBuffer.clampCursor buf.text buf.cursorOffset + min len (buf.imeCursorScalar.getD len)

def editComposition (buf : ComposerBuffer) (ev : Event) : ComposerBuffer :=
  match ev with
  | .preedit text cb ce =>
    { buf.setPreedit text with imeCursorScalar := (ImeCaret.fromBytes text cb ce).scalar }
  | .imeBatch db da commit text cb ce =>
    let edited :=
      if db == 0 && da == 0 && !commit.isEmpty then
        buf.applyImeBatchReplacingSelection db da commit text
      else
        buf.applyImeBatch db da commit text
    { edited with imeCursorScalar := (ImeCaret.fromBytes text cb ce).scalar }
  | .text text =>
    if text.isEmpty then buf else { buf.insertTextReplacingSelection text with imeCursorScalar := none }
  | _ => buf

def cancelComposition (buf : ComposerBuffer) : ComposerBuffer :=
  { buf.setPreedit "" with imeCursorScalar := none }

def DesktopState.withImeVisibility (st : DesktopState) (ev : Event) : DesktopState :=
  match ev with
  | .preedit text cb ce | .imeBatch _ _ _ text cb ce =>
    { st with imeCursorHidden := ImeCaret.shouldHide text cb ce }
  | .text text => if text.isEmpty then st else { st with imeCursorHidden := false }
  | .composerReturn true => { st with imeCursorHidden := false }
  | _ => st

/-- Cancel any active IME preedit across all editable buffers while preserving committed draft text. -/
def DesktopState.clearAllPreedit (st : DesktopState) : DesktopState :=
  { st with
    imeCursorHidden := false
    composerDragOwner := none
    composer := cancelComposition st.composer
    cloudDraft := cancelComposition st.cloudDraft
    settingsApiUrl := cancelComposition st.settingsApiUrl
    searchBuffer := cancelComposition st.searchBuffer
    missionMenu := st.missionMenu.map fun m => { m with draft := cancelComposition m.draft } }

/-- Like `clearAllPreedit`, also reporting whether any buffer held non-empty preedit text. -/
def DesktopState.clearAllPreeditChecked (st : DesktopState) : DesktopState × Bool :=
  let hadPreedit :=
    !st.composer.imePreeditText.isEmpty ||
    !st.cloudDraft.imePreeditText.isEmpty ||
    !st.settingsApiUrl.imePreeditText.isEmpty ||
    !st.searchBuffer.imePreeditText.isEmpty ||
    st.missionMenu.any (fun m => !m.draft.imePreeditText.isEmpty)
  if hadPreedit then (st.clearAllPreedit, true) else (st, false)

/-- Logical text-input session identity for Wayland `zwp_text_input_v3` cycling.
    Changes whenever the active text buffer switches logically even when its `EntityId`
    (such as `1` for composer, inline Rename, or draft directory) stays the same. -/
def desktopImeSessionKey (st : DesktopState) : String :=
  let modalTag := match st.modal with
    | .none => "none"
    | .searchPalette .. => "search"
    | .newMission .. => "newMission"
  let menuTag := match st.missionMenu with
    | none => "none"
    | some m => s!"{reprStr m.page}:{m.mission}:{m.trigger}"
  let screenBucket := match st.screen with
    | .controlEmpty | .controlPopulated | .newMissionDialog => "draft"
    | s => reprStr s
  s!"{screenBucket}|{st.openMission.getD ""}|{st.cloudMission}|{modalTag}|{menuTag}|{st.imeResetGen}"

def resetSelection (st : DesktopState) (card : Option MissionSummaryCard) : DesktopState :=
  let cloud := card.filter fun c => st.screen == .missionTranscript && c.backend.startsWith "cloud_"
  let st := cloud.elim st fun c => st.openCloud c.missionId
  let mid := if cloud.isSome then none else card.map (·.missionId)
  { st with
    selectionAnchor := card.map (fun c => "mission:" ++ c.missionId)
    unconfirmedSend := none, writeError := "", imeResetGen := st.imeResetGen + 1, imeCursorHidden := false
    voicePhase := .idle, voiceGeneration := st.voiceGeneration + 1, openMission := mid, missionMenu := none, stream := { shown := [], pending := [], renders := 1 }, liveTurns := [], liveTurnIds := [], unmatchedCanonicalTexts := [], livePersistedCount := 0, historyHasMore := false, historyNextCursor := none, historyLoading := false, historyLoadError := false, scroll := {}
    composer := { isRunning := card.any (·.isRunning) }
    messageSent := false, missionStopped := false, missionArchived := false, sidePanelOpen := false, attachCount := 0
    sidebarRows := st.sidebarRows.map fun row => { row with selected := row.widgetId == (card.map (·.widgetId)).getD 101 } }

def DesktopState.showsHistoryBanner (st : DesktopState) : Bool :=
  st.liveData && (st.historyHasMore || st.historyLoading || st.historyLoadError)

def DesktopState.canLoadOlderHistory (st : DesktopState) : Bool :=
  st.liveData && st.screen == .missionTranscript && st.openMission.isSome &&
    st.historyHasMore && st.historyNextCursor.isSome && !st.historyLoading

def DesktopState.canAutoLoadOlderHistory (st : DesktopState) : Bool :=
  st.canLoadOlderHistory && !st.historyLoadError

def requestOlderHistory (st : DesktopState) : DesktopState :=
  if st.canLoadOlderHistory then
    { st with historyLoading := true, historyLoadError := false }
  else st

/-- Apply an absolute user scroll target offset to the transcript viewport (e.g. scrollbar drag /
track jump), automatically triggering an on-demand older-history page fetch when moving upward into
the top threshold. -/
def stepTranscriptScrollTo (st : DesktopState) (contentSub viewportSub targetTopSub : SubPx) :
    Option DesktopState :=
  let current := st.scroll.onLayout contentSub viewportSub
  let next := current.onUserScrollTo contentSub viewportSub targetTopSub
  let nearTop := next.topSub < current.topSub && next.topSub <= transcriptNearTopSub && st.canAutoLoadOlderHistory
  if next == current && !nearTop then none
  else
    let scrolled := if nearTop && next.pinned then { next with pinned := false } else next
    let st' := { st with scroll := scrolled }
    some (if nearTop then requestOlderHistory st' else st')

/-- Apply a vertical scroll delta to the transcript viewport, automatically triggering
an on-demand older-history page fetch when scrolling upward into the top threshold. -/
def stepTranscriptScroll (st : DesktopState) (contentSub viewportSub : SubPx) (dy : Int) :
    Option DesktopState :=
  let current := st.scroll.onLayout contentSub viewportSub
  let next := current.onUserScroll contentSub viewportSub dy
  let nearTop := dy < 0 && next.topSub <= transcriptNearTopSub && st.canAutoLoadOlderHistory
  if next == current && !nearTop then none
  else
    let scrolled := if nearTop && next.pinned then { next with pinned := false } else next
    let st' := { st with scroll := scrolled }
    some (if nearTop then requestOlderHistory st' else st')

/-- Apply an absolute vertical scroll target (`Event.scrollTo`) to a scrollable desktop viewport
(`composerViewportId`, `rosterViewportId`, `fleetViewportId`, or `transcriptViewportId`), clamped
to `[0, limitY]` and updating `Orb.Scroll` pinning for `transcriptViewportId`. -/
def applyScrollRegionTo (scale : Nat) (regionId : WidgetId) (bounds : Rect)
    (limitY currentOffsetY targetOffsetY : SubPx) (st : DesktopState) : DesktopState × Damage := Id.run do
  if !st.missionMenu.isNone || st.modal != .none then
    return (st, none)
  let h := bounds.h.toNat
  let content := limitY + h
  let clamped := min limitY targetOffsetY
  let damage := some (roundRectOut scale bounds)
  if regionId == Widgets.composerViewportId then
    let draft := if st.screen == .cloud then st.cloudDraft else st.composer
    if clamped == draft.wheelTop.getD currentOffsetY then return (st, none)
    let next := { draft with wheelTop := some clamped }
    if st.screen == .cloud then return ({ st with cloudDraft := next }, damage)
    return ({ st with composer := next }, damage)
  if regionId == rosterViewportId then
    if clamped == st.rosterTopSub then return (st, none)
    return ({ st with rosterTopSub := clamped }, damage)
  if regionId == fleetViewportId && (st.screen == .machinesFleet || st.screen == .inference) then
    if clamped == st.fleetTopSub then return (st, none)
    return ({ st with fleetTopSub := clamped }, damage)
  if regionId == transcriptViewportId && (st.screen == .missionTranscript || st.screen == .missionSplitDiff) then
    if st.liveData then
      let some st' := stepTranscriptScrollTo st content h clamped | return (st, none)
      return (st', damage)
    else
      let current := if !st.scrolledManually then { pinned := false, topSub := 0 } else st.scroll.onLayout content h
      let next := current.onUserScrollTo content h clamped
      if next == current && st.scrolledManually then return (st, none)
      return ({ st with scroll := next, scrolledManually := true }, damage)
  return (st, none)

/-! ## 3. Canonical Screen Fixtures (`01` .. `09`) -/

/-- Default sidebar rows highlighting the active `ScreenId`. -/
def defaultSidebarRows (scr : ScreenId) : List ChromeSidebarRow :=
  let isControl :=
    match scr with
    | .controlEmpty | .controlPopulated | .searchDialog | .newMissionDialog | .toastNotifications => true
    | _ => false
  let isTranscript := scr == .missionTranscript
  let isDiff := scr == .missionSplitDiff
  let isMachines := scr == .machinesFleet
  let isSettings := scr == .settingsGeneral
  [ { widgetId := 101, rowId := "nav:control", kind := "nav", title := "Control Center", shortcut := "⌘1", badge := if scr == .controlPopulated then 3 else 0, selected := isControl }
  , { widgetId := 102, rowId := "nav:machines", kind := "nav", title := "Compute Fleet", shortcut := "⌘2", badge := 4, selected := isMachines }
  , { widgetId := 103, rowId := "nav:settings", kind := "footer", title := "Settings", selected := isSettings }
  , { widgetId := 108, rowId := "section:projects", kind := "section", title := "Projects" }
  , { widgetId := 104, rowId := "proj:lean-ui", kind := "project", depth := 0, title := "lean-ui (Native Shell)", subtitle := "v4.36.0" }
  , { widgetId := 105, rowId := "m:m-active", kind := "mission", depth := 1, title := "W3: OrbDesktop Shell", status := "running", shortcut := "m-active", selected := isTranscript }
  , { widgetId := 106, rowId := "m:m-diff", kind := "mission", depth := 1, title := "W2B: Split Diff Viewer", status := "completed", shortcut := "m-diff", selected := isDiff }
  , { widgetId := 107, rowId := "m:m-spec", kind := "mission", depth := 1, title := "W1: 124/124 Spec Gate", status := "completed", shortcut := "m-spec" }
  ]

/-- Canonical populated mission cards for `02_control_populated`, `07_search_dialog`, `08_new_mission_dialog`, and `09_toast_notifications`. -/
def defaultMissionCards : List MissionSummaryCard :=
  [ { widgetId := 211
      missionId := "m-active"
      title := "Wave 3 — OrbDesktop Shell Replacement & 36-Golden Parity"
      project := "lean-ui"
      track := "w3-orb-desktop"
      model := "builtin/smart"
      status := "running"
      updatedLabel := "fixed 12:00 UTC"
      summaryText := "Replacing WebKitGTK + SolidJS with pure Lean 4 Layout, Scene, Widgets, and Vulkan 1.3 SDF." }
  , { widgetId := 212
      missionId := "m-approve"
      title := "Approval Required — Production Release Sign-off & Bundle Harvest"
      project := "lean-ui"
      track := "release-gate"
      model := "opus-4-6"
      status := "awaiting_approval"
      updatedLabel := "fixed 11:58 UTC"
      summaryText := "Touch ID / operator approval requested before publishing attested git bundle to main." }
  , { widgetId := 213
      missionId := "m-diff"
      title := "Wave 2B — Reusable Widget Library & Canary Verification"
      project := "lean-ui"
      track := "w2-canary"
      model := "builtin/smart"
      status := "completed"
      updatedLabel := "fixed 11:45 UTC"
      summaryText := "VirtualList, RichText, DiffViewer, MermaidSvg, Overlays, and Composer verified." }
  ]

/-- Canonical compute fleet cards for `05_machines_fleet`. -/
def defaultFleetMachines : List FleetMachineCard :=
  [ { widgetId := 221
      machineId := "mm-large-a"
      name := "large-a (boat.dev EU)"
      roleLabel := "Managed VM · Zen 5 AVX-512"
      cpuRamSpec := "8 vCPU · 16 GB RAM · 125 GB NVMe"
      state := "running"
      ttlLabel := "TTL 55m remaining"
      costLabel := "$0.072 / hr"
      activeMissions := 2 }
  , { widgetId := 222
      machineId := "mm-default-b"
      name := "default-b (boat.dev EU)"
      roleLabel := "Managed VM · Gate Verifier"
      cpuRamSpec := "4 vCPU · 8 GB RAM · 50 GB NVMe"
      state := "ready"
      ttlLabel := "TTL 42m remaining"
      costLabel := "$0.036 / hr"
      activeMissions := 1 }
  , { widgetId := 223
      machineId := "node-core-01"
      name := "orb-core-primary"
      roleLabel := "Static Fleet Host · Primary"
      cpuRamSpec := "16 vCPU · 32 GB RAM · 512 GB NVMe"
      state := "running"
      ttlLabel := "Always-On Static"
      costLabel := "$0.000 / hr"
      activeMissions := 3 }
  ]

/-- Canonical command palette (`07_search_dialog`) specification. -/
def defaultSearchDialogSpec : SearchDialogSpec :=
  { inputWidgetId := 701
    query := "mission"
    placeholder := "Search missions, commands, or files..."
    selectedIdx := 0
    items := [
      { widgetId := 702, title := "Mission: Wave 3 — OrbDesktop Shell Replacement", subtitle := "lean-ui · running", category := "Mission", shortcut := "↵" },
      { widgetId := 703, title := "Mission: Wave 2B — Split Diff & Widget Library", subtitle := "lean-ui · completed", category := "Mission", shortcut := "⌘2" },
      { widgetId := 704, title := "Command: Launch New Mission...", subtitle := "Open modal mission launcher", category := "Command", shortcut := "⌘N" },
      { widgetId := 705, title := "View: Compute Fleet & Managed VMs", subtitle := "3 nodes online", category := "Navigation", shortcut := "⌘M" }
    ] }

/-- Canonical New Mission modal dialog (`08_new_mission_dialog`) components. -/
def defaultNewMissionModal : ActiveModal :=
  let dlg : DialogSpec := {
    dialogId := 800
    title := "Launch New Mission"
    description := "Configure target repository, track identity, and reasoning model."
    confirmLabel := "Launch"
    cancelLabel := "Cancel"
    confirmButtonId := 805
    cancelButtonId := 804
    dangerConfirm := false
  }
  let titleField : FieldSpec := {
    id := 801
    label := "Mission Title"
    value := "Verify Wave 3 OrbDesktop 36-golden suite"
    placeholder := "Enter mission title..."
  }
  let repoField : FieldSpec := {
    id := 802
    label := "Project & Track"
    value := "lean-ui / w3-orb-desktop"
    placeholder := "project / track"
  }
  let modelSelect : SelectSpec := {
    triggerId := 803
    label := "Model Override"
    selectedIdx := 0
    isOpen := false
    options := [
      { value := "builtin/smart", label := "builtin/smart (Opencode Fast)", optionWidgetId := 811 },
      { value := "opus-4-6", label := "claude-opus-4-6 (Deep Review)", optionWidgetId := 812 }
    ]
  }
  .newMission dlg titleField repoField modelSelect

/-- Canonical toast notifications stack for `09_toast_notifications`. -/
def defaultToastStack : List ToastSpec :=
  [ { id := 901
      kind := .success
      title := "Mechanical Gate 1 Passed (124/124 Tight Specs)"
      message := "All 124 kernel-checked specifications verified with zero vacuous theorems in LeanUISpec."
      dismissButtonId := some 911 }
  , { id := 902
      kind := .info
      title := "Managed VM large-a Enrolled"
      message := "8 vCPU / 16 GB RAM ready on Zen 5 AVX-512 node."
      dismissButtonId := some 912 }
  , { id := 903
      kind := .warning
      title := "VM TTL Notice (15m Remaining)"
      message := "Call extend_managed_machine or harvest bundle before expiry."
      dismissButtonId := some 913 }
  ]

/-- Construct the canonical `DesktopState` for any `ScreenId`, theme (`isDark`), and `scale120`. -/
def DesktopState.forScreen (scr : ScreenId) (isDark : Bool := true) (scale120 : Nat := 120) : DesktopState :=
  let th := if isDark then orbDarkTheme else orbLightTheme
  let modalState : ActiveModal :=
    match scr with
    | .searchDialog     => .searchPalette defaultSearchDialogSpec
    | _                 => .none
  let toastsList : List ToastSpec :=
    match scr with
    | .toastNotifications => defaultToastStack
    | _                   => []
  let cardsList : List MissionSummaryCard :=
    match scr with
    | .controlEmpty => []
    | _             => defaultMissionCards
  let composerText : String :=
    match scr with
    | .newMissionDialog  => "Verify Wave 3 OrbDesktop 36-golden suite"
    | _                  => ""
  let comp0 : ComposerBuffer := {
    composerWidgetId := 1
    sendButtonId := some 2
    attachButtonId := some 3
    isRunning := scr == .missionTranscript || scr == .missionSplitDiff
    placeholder := if scr == .missionTranscript || scr == .missionSplitDiff then "Send follow-up" else "Describe a task, / for commands, @ for context"
  }
  let comp1 := if composerText.isEmpty then comp0 else comp0.insertText composerText
  { screen := scr
    theme := th
    scale120 := scale120
    scroll := { pinned := true, topSub := 0 }
    stream := { shown := ["Wave 3 OrbDesktop native Wayland + Vulkan 1.3 shell ready."], pending := [], renders := 1 }
    syncCursor := { epoch := 1, seq := 42 }
    sidebarRows := defaultSidebarRows scr
    missionCards := cardsList
    fleetMachines := defaultFleetMachines
    toasts := toastsList
    modal := modalState
    composer := comp1
    sidePanelOpen := scr == .missionSplitDiff }

/-- Widget IDs admitted by the Search Dialog trap, including its pointer-only backdrop. -/
def searchModalTrapIds (spec : SearchDialogSpec) : List EntityId :=
  [ spec.inputWidgetId
  , searchClearId
  , searchEscId
  , searchBackdropId
  , searchTabAllId
  , searchTabUserId
  , searchTabAssistantId
  , searchTabTitlesId
  , searchTabToolsId
  , searchProjectFilterId
  , searchTimeFilterId
  , searchSortOrderId
  , searchOpenId
  ] ++ spec.items.map (·.widgetId)

/-- Active modal focus traps for `st` (pushed when opening a modal and popped on close). -/
def desktopFocusTraps (st : DesktopState) : List (List EntityId) :=
  match st.modal with
  | .none => []
  | .searchPalette spec => [searchModalTrapIds spec]
  | .newMission dlg titleF repoF modelSel =>
    [[titleF.id, repoF.id, modelSel.triggerId] ++ dialogTrapIds dlg]

/-- Compute the initial `FocusState` (including modal focus traps when a dialog is open) for a `DesktopState`. -/
def DesktopState.initialFocusState (st : DesktopState) : FocusState :=
  match st.modal with
  | .none =>
    { owner := none, traps := [] }
  | .searchPalette spec =>
    { owner := some spec.inputWidgetId, traps := desktopFocusTraps st }
  | .newMission _ titleF _ _ =>
    { owner := some titleF.id, traps := desktopFocusTraps st }

/-- Sidebar width in logical `SubPx`: `--sb-w` of the SolidJS desktop (`220 px`). -/
@[inline] def chromeSidebarWidthSub : SubPx := pxToSub 220

def DesktopState.sidebarWidth (st : DesktopState) : SubPx :=
  if st.sidebarHidden then 0 else chromeSidebarWidthSub

def sidebarToggleId : WidgetId := 117

/-- Title row height in logical `SubPx`: `--tb-h` (`35 px`). -/
@[inline] def chromeHeaderHeightSub : SubPx := pxToSub 35

/-- Composer dock height in logical `SubPx` (`104 px`): `10 px` above the `42 px` composer, the
`36 px` row under it and `16 px` below. -/
@[inline] def chromeComposerHeightSub : SubPx := pxToSub 104

/-- Device-pixel band the composer paints into: right of the sidebar, the composer dock at the
bottom of `viewport` (device pixels), rounded outward. -/
def composerDamageRect (scale120 : Nat) (viewport : Rect) (sidebarWidth := chromeSidebarWidthSub) : Rect :=
  let x0 := floorDev scale120 (Int.ofNat sidebarWidth)
  let h := ceilDev scale120 (Int.ofNat chromeComposerHeightSub)
  { x := viewport.x + x0, y := viewport.bottom - h, w := viewport.w - x0, h := h }

/-- Device-pixel band occupied by the live transcript. Stream deltas repaint this band only; the
sidebar, header and composer retain their framebuffer pixels. -/
def transcriptDamageRect (scale120 : Nat) (viewport : Rect) (sidebarWidth := chromeSidebarWidthSub) : Rect :=
  let x0 := floorDev scale120 (Int.ofNat sidebarWidth)
  let y0 := ceilDev scale120 (Int.ofNat chromeHeaderHeightSub)
  let bottom := viewport.bottom - ceilDev scale120 (Int.ofNat chromeComposerHeightSub)
  { x := viewport.x + x0, y := viewport.y + y0, w := viewport.w - x0, h := max 0 (bottom - (viewport.y + y0)) }

/-- Filter and order Search Dialog items according to query, filter tab, project filter, time filter, and sort order. -/
def filterSearchItemsWithFilters (spec : SearchDialogSpec)
    (filterTab projectFilter timeFilter sortOrder : String) : List SearchItem :=
  let base := filterSearchItems spec
  let byTab :=
    if filterTab == "All" then base
    else if filterTab == "Titles" then base.filter fun it => it.category == "Mission" || it.category == "Mission (Active)" || it.category == "Diff"
    else if filterTab == "Tools" then base.filter fun it =>
      it.category == "Compute" || it.category == "Action" || it.category == "Command" || it.category == "Navigation"
    else if filterTab == "User" then base.filter fun it => it.category == "Action" || it.category == "Mission"
    else if filterTab == "Assistant" then base.filter fun it => it.category != "Action"
    else base
  let byProj :=
    if projectFilter == "All projects" then byTab
    else byTab.filter fun it => containsSubstrCI it.subtitle projectFilter || containsSubstrCI it.title projectFilter
  let byTime :=
    if timeFilter == "Any time" then byProj
    else byProj.filter fun it =>
      !containsSubstrCI it.subtitle "completed" &&
      !containsSubstrCI it.subtitle "acknowledged" &&
      !containsSubstrCI it.subtitle "archived"
  if sortOrder == "Newest" then byTime.reverse else byTime

/-- Build the search palette specification for the current state (live missions when connected,
    canonical fixture items otherwise). -/
def openSearchModal (st : DesktopState) : DesktopState :=
  let items : List SearchItem :=
    if st.liveData then
      st.missionCards.mapIdx fun i card =>
        { widgetId := liveSearchResultWidgetId i
          title := card.title
          subtitle := (if card.project.isEmpty then "default" else card.project) ++ " · " ++ card.status
          category := "Mission"
          shortcut := "↵" }
    else defaultSearchDialogSpec.items
  let query := if st.liveData then "" else st.searchBuffer.text
  let spec : SearchDialogSpec :=
    { defaultSearchDialogSpec with
      query := query
      selectedIdx := 0
      items := items }
  { st.clearAllPreedit with
    modal := .searchPalette spec
    searchBuffer := { text := query, cursorOffset := query.length } }

private def closeSearchModal (st : DesktopState) : DesktopState :=
  let nextScreen := if st.screen == .searchDialog then .controlPopulated else st.screen
  { st.clearAllPreedit with
    modal := .none
    screen := nextScreen }

private def fixtureMissionRunning (mid : Option String) : Bool :=
  mid.isNone || mid == some "m:0"

private def fixtureScreenPlaceholder (scr : ScreenId) : String :=
  if scr == .missionTranscript || scr == .missionSplitDiff then "Send follow-up"
  else "Describe a task, / for commands, @ for context"

private def normalizeFixtureScreen (st : DesktopState) (targetMission : Option String := none)
    (prevScreen : Option ScreenId := none) : DesktopState :=
  let isMission := st.screen == .missionTranscript || st.screen == .missionSplitDiff
  let nextMission := if isMission then targetMission else none
  let nextSidePanelOpen :=
    if st.screen == .missionSplitDiff then true
    else if !isMission || prevScreen == some .missionSplitDiff then false
    else st.sidePanelOpen
  let nextSidePanelTab :=
    if st.screen == .missionSplitDiff then "diff" else st.sidePanelTab
  { st with
    openMission := nextMission
    sidePanelOpen := nextSidePanelOpen
    sidePanelTab := nextSidePanelTab
    attachCount := 0
    composer := { st.composer with
      isRunning := isMission && fixtureMissionRunning nextMission
      placeholder := fixtureScreenPlaceholder st.screen } }

/-- Record current `(screen, openMission)` in `navHistory` before navigating to `next`.
    Bumps `imeResetGen` whenever an active IME preedit is cleared so Wayland `zwp_text_input_v3`
    cycles cleanly even across same-bucket draft transitions. -/
def pushNavScreen (st : DesktopState) (next : ScreenId) (nextMission : Option String := none) : DesktopState :=
  let (cleared, hadPreedit) := st.clearAllPreeditChecked
  let bumpedGen := if hadPreedit then cleared.imeResetGen + 1 else cleared.imeResetGen
  let cur : NavEntry := { screen := st.screen, missionId := st.openMission }
  if st.screen == next && st.openMission == nextMission then
    if hadPreedit then { cleared with imeResetGen := bumpedGen } else st
  else
    let base := { cleared with
      screen := next
      imeResetGen := bumpedGen
      navHistory := cur :: cleared.navHistory.take 15
      navForward := [] }
    if st.liveData then base
    else normalizeFixtureScreen base nextMission (some st.screen)

/-- Restore a `NavEntry` cleanly while preserving `openMission`, `sidebarRows.selected`, and live invariants. -/
def restoreNavEntry (st : DesktopState) (entry : NavEntry) (hist fwd : List NavEntry) : DesktopState :=
  let (cleared, hadPreedit) := st.clearAllPreeditChecked
  let prevScreen := st.screen
  let st := { cleared with imeResetGen := if hadPreedit then cleared.imeResetGen + 1 else cleared.imeResetGen }
  if st.liveData then
    let base := { st with modal := .none, multiRows := [], selectionAnchor := none, navHistory := hist, navForward := fwd }
    if entry.screen == .missionTranscript then
      match entry.missionId.bind fun mid => st.missionCards.find? (·.missionId == mid) with
      | some card => resetSelection { base with screen := .missionTranscript } (some card)
      | none =>
        let cleared := resetSelection { base with screen := .controlEmpty } none
        { cleared with sidebarRows := cleared.sidebarRows.map fun r => { r with selected := r.widgetId == 101 } }
    else
      let cleared := resetSelection { base with screen := entry.screen } none
      let activeWid : Option WidgetId := match entry.screen with
        | .controlEmpty | .controlPopulated => some 101
        | .inbox => some 102
        | .cloud => some 111
        | .machinesFleet => some 112
        | .inference => some 113
        | .resources => some 114
        | .settingsGeneral => some 103
        | _ => none
      { cleared with sidebarRows := cleared.sidebarRows.map fun r => { r with selected := activeWid == some r.widgetId } }
  else
    normalizeFixtureScreen
      { st with
        screen := entry.screen
        modal := .none
        navHistory := hist
        navForward := fwd
        sidebarRows := defaultSidebarRows entry.screen }
      entry.missionId (some prevScreen)

private def toggleSidePanel (st : DesktopState) (tab : String) : DesktopState :=
  if st.sidePanelOpen && st.sidePanelTab == tab then
    let nextScreen := if !st.liveData && st.screen == .missionSplitDiff then .missionTranscript else st.screen
    { st with sidePanelOpen := false, screen := nextScreen }
  else
    let nextScreen :=
      if !st.liveData && st.screen == .missionTranscript && tab == "diff" then .missionSplitDiff
      else if !st.liveData && st.screen == .missionSplitDiff && tab != "diff" then .missionTranscript
      else st.screen
    { st with sidePanelOpen := true, sidePanelTab := tab, screen := nextScreen }

private def stepSharedControls (st : DesktopState) (id : WidgetId) : Option DesktopState :=
  if id == sidePanelDiffId then some (toggleSidePanel st "diff")
  else if id == sidePanelFilesId then some (toggleSidePanel st "files")
  else if id == sidePanelChatId then some (toggleSidePanel st "chat")
  else if id == sidePanelCloseId then
    let nextScreen := if !st.liveData && st.screen == .missionSplitDiff then .missionTranscript else st.screen
    some { st with sidePanelOpen := false, screen := nextScreen }
  else if id == sidebarSearchId then some (openSearchModal st)
  else if id == sidebarBackId then
    match st.navHistory with
    | prev :: rest =>
      let cur : NavEntry := { screen := st.screen, missionId := st.openMission }
      some (restoreNavEntry st prev rest (cur :: st.navForward.take 15))
    | [] => some st
  else if id == sidebarForwardId then
    match st.navForward with
    | fwd :: rest =>
      let cur : NavEntry := { screen := st.screen, missionId := st.openMission }
      some (restoreNavEntry st fwd (cur :: st.navHistory.take 15) rest)
    | [] => some st
  else if id == diffRefId then
    let nextRef := if st.diffRef == "Working tree vs HEAD" then "HEAD~1 vs HEAD" else "Working tree vs HEAD"
    some { st with diffRef := nextRef }
  else if id == diffUnifiedId then some { st with diffMode := "unified" }
  else if id == diffSplitId then some { st with diffMode := "split" }
  else if id == splitHeaderSplitId then
    if !st.liveData && st.screen == .missionSplitDiff then
      some { st with screen := .missionTranscript, sidePanelOpen := true, sidePanelTab := "diff" }
    else
      some { st with diffMode := if st.diffMode == "split" then "unified" else "split" }
  else if id == splitHeaderExpandId then
    some { st with diffMode := if st.diffMode == "unified" then "split" else "unified" }
  else if id == splitHeaderSidebarId then some { st with sidebarHidden := !st.sidebarHidden }
  else if id == splitHeaderSearchId then some (openSearchModal st)
  else if id == splitHeaderFilesTabId then
    let nextScreen := if !st.liveData && st.screen == .missionSplitDiff then .missionTranscript else st.screen
    some { st with sidePanelOpen := true, sidePanelTab := "files", screen := nextScreen }
  else if id == splitHeaderChangesTabId then
    let nextScreen := if !st.liveData && st.screen == .missionTranscript then .missionSplitDiff else st.screen
    some { st with sidePanelOpen := true, sidePanelTab := "diff", screen := nextScreen }
  else if id == diffRefreshId || id == splitHeaderRefreshId then some { st with diffRefreshCount := st.diffRefreshCount + 1 }
  else if id == splitHeaderCloseId then
    let nextScreen := if !st.liveData && st.screen == .missionSplitDiff then .missionTranscript else st.screen
    some { st with sidePanelOpen := false, screen := nextScreen }
  else if id == diffFileChipId then some { st with diffSelectedFile := if st.diffSelectedFile == 0 then 1 else 0 }
  else if id == fleetLocalId then some { st with selectedMachineId := "local" }
  else if id == fleetCoreId then some { st with selectedMachineId := "core" }
  else if id == fleetPrimaryId then some { st with selectedMachineId := "node-core-01" }
  else if id == fleetLargeAId then some { st with selectedMachineId := "mm-large-a" }
  else if id == fleetDefaultBId then some { st with selectedMachineId := "mm-default-b" }
  else if id == fleetSoftwareId then some { st with selectedMachineId := "agent-software" }
  else if id == fleetCopyKeyId then some { st with copiedPalomaKey := true }
  else if id == settingsTabAccountId then some { st with settingsTab := "Account" }
  else if id == settingsTabUsersId then some { st with settingsTab := "Users" }
  else if id == settingsTabTelemetryId then some { st with settingsTab := "Usage telemetry" }
  else if id == settingsDisconnectId then some { st with settingsActionNote := "Disconnected" }
  else if id == settingsConnectGhId then some { st with settingsActionNote := "Connect GitHub" }
  else if id == settingsRefreshCloudId then some { st with settingsActionNote := "Accounts refreshed" }
  else if id == settingsThemeId then
    let nextTheme := if st.theme.isDark then orbLightTheme else orbDarkTheme
    some { st with theme := nextTheme }
  else if id == settingsSyncId then
    let nextSync := if st.settingsSyncMode == "Auto" then "Paused" else "Auto"
    some { st with settingsSyncMode := nextSync }
  else if id == 3 then some { st with attachCount := if st.attachCount == 0 then 1 else 0 }
  else none

/-- Apply an updated Search palette buffer, preserving `selectedIdx` whenever `buf.displayText`
    matches `spec.query` and returning damage only when the buffer or modal spec actually changed. -/
def applySearchBuffer (viewport : Rect) (st : DesktopState) (spec : SearchDialogSpec)
    (buf : ComposerBuffer) : DesktopState × Damage :=
  let nextIdx := if buf.displayText == spec.query then spec.selectedIdx else 0
  let spec' := { spec with query := buf.displayText, selectedIdx := nextIdx }
  let changed := buf != st.searchBuffer || spec' != spec
  ({ st with searchBuffer := buf, modal := .searchPalette spec' }, if changed then some viewport else none)

/-- Apply an editing key (`Backspace`, `Delete`, caret movement, undo/redo) to the active
    Search palette buffer, preserving `selectedIdx` whenever the query text itself is unchanged. -/
def stepSearchEditKey (viewport : Rect) (st : DesktopState) (spec : SearchDialogSpec)
    (key mods : UInt32) : Option (DesktopState × Damage) :=
  (st.searchBuffer.editKey? key mods).map (applySearchBuffer viewport st spec)

/-- Handle events while the Search Dialog modal overlay is open (shared across live and fixture modes). -/
def stepSearchModal (viewport : Rect) (st : DesktopState) (spec : SearchDialogSpec) (ev : Event) :
    DesktopState × Damage := Id.run do
  let visible := filterSearchItemsWithFilters spec st.searchFilterTab st.searchProjectFilter st.searchTimeFilter st.searchSortOrder
  let openItem (idx : Nat) : DesktopState :=
    let closed := closeSearchModal st
    match visible[idx]? with
    | none => closed
    | some item =>
      if st.liveData then
        let card? :=
          if item.widgetId >= liveSearchResultBaseId then
            st.missionCards[item.widgetId - liveSearchResultBaseId]?
          else none
        match card? with
        | some card => resetSelection (pushNavScreen closed .missionTranscript (some card.missionId)) (some card)
        | none => closed
      else
        match item.widgetId with
        | 702 => pushNavScreen closed .missionTranscript
        | 703 => pushNavScreen closed .missionSplitDiff
        | 704 => pushNavScreen closed .newMissionDialog
        | 705 => pushNavScreen closed .machinesFleet
        | _ => closed
  match ev with
  | .key key _ state =>
    if state == .released then return (st, none)
    if key == 0xff1b || key == 0x1b then return (closeSearchModal st, some viewport)
    if key == 0xff52 then
      let idx := spec.selectedIdx - 1
      return ({ st with modal := .searchPalette { spec with selectedIdx := idx } }, some viewport)
    if key == 0xff54 then
      let maxIdx := if visible.isEmpty then 0 else visible.length - 1
      let idx := min maxIdx (spec.selectedIdx + 1)
      return ({ st with modal := .searchPalette { spec with selectedIdx := idx } }, some viewport)
    return (st, none)
  | .composerReturn false =>
    if !st.searchBuffer.imePreeditText.isEmpty then return (st, none)
    return (openItem spec.selectedIdx, some viewport)
  | .text .. | .preedit .. | .imeBatch .. =>
    return applySearchBuffer viewport (st.withImeVisibility ev) spec (editComposition st.searchBuffer ev)
  | .activate id =>
    let resetSpec : SearchDialogSpec := { spec with selectedIdx := 0 }
    if id == searchEscId || id == searchBackdropId then
      return (closeSearchModal st, some viewport)
    if id == searchClearId then
      let buf : ComposerBuffer := {}
      return ({ st with searchBuffer := buf, imeCursorHidden := false, imeResetGen := st.imeResetGen + 1, modal := .searchPalette { spec with query := "", selectedIdx := 0 } }, some viewport)
    if id == searchOpenId then
      return (openItem spec.selectedIdx, some viewport)
    if id == searchTabAllId then return ({ st with searchFilterTab := "All", modal := .searchPalette resetSpec }, some viewport)
    if id == searchTabUserId then return ({ st with searchFilterTab := "User", modal := .searchPalette resetSpec }, some viewport)
    if id == searchTabAssistantId then return ({ st with searchFilterTab := "Assistant", modal := .searchPalette resetSpec }, some viewport)
    if id == searchTabTitlesId then return ({ st with searchFilterTab := "Titles", modal := .searchPalette resetSpec }, some viewport)
    if id == searchTabToolsId then return ({ st with searchFilterTab := "Tools", modal := .searchPalette resetSpec }, some viewport)
    if id == searchProjectFilterId then
      let choices : List String :=
        if st.liveData then
          let slugs := (st.sidebarRows.filter (·.kind == "project")).map fun r => (r.rowId.drop 8).toString
          "All projects" :: (if slugs.isEmpty then ["lean-ui"] else slugs)
        else ["All projects", "lean-ui"]
      let idx := choices.idxOf st.searchProjectFilter
      let next := choices.getD ((idx + 1) % choices.length) "All projects"
      return ({ st with searchProjectFilter := next, modal := .searchPalette resetSpec }, some viewport)
    if id == searchTimeFilterId then
      let next := if st.searchTimeFilter == "Any time" then "Last 24h" else "Any time"
      return ({ st with searchTimeFilter := next, modal := .searchPalette resetSpec }, some viewport)
    if id == searchSortOrderId then
      let next := if st.searchSortOrder == "Relevance" then "Newest" else "Relevance"
      return ({ st with searchSortOrder := next, modal := .searchPalette resetSpec }, some viewport)
    if let some idx := visible.findIdx? (·.widgetId == id) then
      if idx == spec.selectedIdx then return (openItem idx, some viewport)
      return ({ st with modal := .searchPalette { spec with selectedIdx := idx } }, some viewport)
    return (st, none)
  | _ => return (st, none)

/-- Pure event reducer for `DesktopState`. A text, preedit or IME edit damages the composer
band exactly when it changed the composer buffer; `viewport` is the window in device pixels. -/
private def stepDesktopInput (scale120 : Nat) (viewport : Rect) (st : DesktopState) (ev : Event) :
    DesktopState × Damage := Id.run do
  if let .searchPalette spec := st.modal then
    return stepSearchModal viewport st spec ev
  if let .key key mods .pressed := ev then
    let primary := (mods &&& 0x0f) == 2 || (mods &&& 0x0f) == 8
    if primary && (key == 0x6b || key == 0x4b) then
      return (openSearchModal st, some viewport)
    if primary && (key == 0x62 || key == 0x42) then
      return ({ st with sidebarHidden := !st.sidebarHidden }, some viewport)
    if primary && key == 0x2c then
      return (pushNavScreen st .settingsGeneral, some viewport)
    if primary && key == 0x5b then
      return ((stepSharedControls st sidebarBackId).getD st, some viewport)
    if primary && key == 0x5d then
      return ((stepSharedControls st sidebarForwardId).getD st, some viewport)
    if primary && (key == 0x6e || key == 0x4e) then
      return (pushNavScreen st .controlEmpty, some viewport)
    if primary && key == 0x33 then
      return (pushNavScreen st .machinesFleet, some viewport)
    if key == 0xff1b || key == 0x1b then
      if st.modal != .none then return ({ st with modal := .none }, some viewport)
      if st.sidePanelOpen then
        let nextScreen := if !st.liveData && st.screen == .missionSplitDiff then .missionTranscript else st.screen
        return ({ st with sidePanelOpen := false, screen := nextScreen }, some viewport)
  if let .activate id := ev then
    if id == sidebarToggleId then
      return ({ st with sidebarHidden := !st.sidebarHidden }, some viewport)
    if let some next := stepSharedControls st id then
      return (next, some viewport)
  let composer :=
    match ev with
    | .composerReturn true => editComposition st.composer (.text "\n")
    | _ => editComposition st.composer ev
  let actionState :=
    match ev with
    | .activate 2 | .composerReturn false =>
      if (ev matches .composerReturn false) && !st.composer.imePreeditText.isEmpty then st
      else if !st.composer.text.isEmpty then
        { st with
          messageSent := true
          imeCursorHidden := false
          scroll := st.scroll.pinBottom
          imeResetGen := st.imeResetGen + 1
          attachCount := 0
          composer := { cancelComposition st.composer with text := "", cursorOffset := 0 } }
      else if st.composer.isRunning then
        { st with missionStopped := true, composer := { st.composer with isRunning := false } }
      else st
    | .activate 101 =>
      if st.screen == .settingsGeneral then
        match st.navHistory with
        | prev :: rest => restoreNavEntry st prev rest ({ screen := st.screen, missionId := st.openMission } :: st.navForward.take 15)
        | [] => pushNavScreen { st with modal := .none } .controlEmpty
      else pushNavScreen { st with modal := .none } .controlEmpty
    | .activate 102 =>
      if st.screen == .settingsGeneral then { st with settingsSection := "Account" }
      else pushNavScreen { st with modal := .none } .inbox
    | .activate 103 => pushNavScreen { st with modal := .none } .settingsGeneral
    | .activate 104 => { st with draftProject := if st.draftProject == "Project 0" then "lean-ui" else "Project 0" }
    | .activate 105 =>
      let nav := pushNavScreen { st with modal := .none } .missionTranscript (some "m:0")
      { nav with
        openMission := some "m:0"
        composer := { nav.composer with isRunning := true, placeholder := "Send follow-up" } }
    | .activate 112 =>
      if st.screen == .settingsGeneral then { st with settingsSection := "Agents" }
      else pushNavScreen { st with modal := .none } .machinesFleet
    | .activate 111 =>
      if st.screen == .settingsGeneral then { st with settingsSection := "Models" }
      else pushNavScreen { st with modal := .none } .cloud
    | .activate 113 =>
      if st.screen == .settingsGeneral then { st with settingsSection := "Security" }
      else pushNavScreen { st with modal := .none } .inference
    | .activate 114 =>
      if st.screen == .settingsGeneral then { st with settingsSection := "Notifications" }
      else pushNavScreen { st with modal := .none } .resources
    | .activate 106 => { st with missionArchived := true }
    | .activate 738 => { st with draftProject := if st.draftProject == "default" then "lean-ui" else "default" }
    | .activate 720 =>
      let m := if st.draftSettings.machine == "core" then "mm-large-a" else "core"
      { st with draftSettings := { st.draftSettings with machine := m } }
    | .activate 721 =>
      let b := if st.draftSettings.backend == "codex" then "claudecode" else "codex"
      { st with draftSettings := { st.draftSettings with backend := b } }
    | .activate 739 => { st with draftDirectory := if st.draftDirectory.isEmpty then "/workspace" else "" }
    | .activate 722 =>
      let m := if st.draftSettings.model == "opus-4-6" then "builtin/smart" else "opus-4-6"
      { st with draftSettings := { st.draftSettings with model := m } }
    | .activate 723 =>
      let e := if st.draftSettings.effort == "high" then "medium" else "high"
      { st with draftSettings := { st.draftSettings with effort := e } }
    | .activate 724 =>
      let p := if st.draftSettings.permission == "acceptEdits" then "supervised" else "acceptEdits"
      { st with draftSettings := { st.draftSettings with permission := p } }
    | .activate 805 =>
      match st.modal with
      | .newMission _ _ _ _ => { st with missionCreated := true, modal := .none }
      | _ => st
    | .activate 804 => { st with modal := .none }
    | .activate 911 => { st with toasts := st.toasts.filter (·.dismissButtonId != some 911) }
    | .activate 912 => { st with toasts := st.toasts.filter (·.dismissButtonId != some 912) }
    | .activate 913 => { st with toasts := st.toasts.filter (·.dismissButtonId != some 913) }
    | .activate id =>
      if id >= 120 && id <= 123 then
        let mid := match id with
          | 120 => "m:80"
          | 121 => "m:60"
          | 122 => "m:40"
          | _ => "m:20"
        let nav := pushNavScreen { st with modal := .none } .missionTranscript (some mid)
        { nav with
          openMission := some mid
          composer := { nav.composer with isRunning := false, placeholder := "Send follow-up" } }
      else if id >= 130 && id <= 149 then { st with draftProject := s!"Project {id - 130}" }
      else st
    | .key 0x1b _ .pressed | .key 0xff1b _ .pressed => { st with modal := .none }
    | _ => st
  let next :=
    match ev with
    | .text _ | .preedit .. | .imeBatch .. | .composerReturn true =>
      { actionState.withImeVisibility ev with composer := composer }
    | _ => actionState
  let activeSettingsSec := if st.settingsSection.isEmpty then "Account" else st.settingsSection
  let actionChanged :=
    match ev with
    | .activate 2 | .composerReturn false => st.composer.isRunning || !st.composer.text.isEmpty
    | .activate 102 => st.screen != .settingsGeneral || activeSettingsSec != "Account"
    | .activate 111 => st.screen != .settingsGeneral || activeSettingsSec != "Models"
    | .activate 112 => st.screen != .settingsGeneral || activeSettingsSec != "Agents"
    | .activate 113 => st.screen != .settingsGeneral || activeSettingsSec != "Security"
    | .activate 114 => st.screen != .settingsGeneral || activeSettingsSec != "Notifications"
    | .activate 101 | .activate 103 | .activate 104 | .activate 105 | .activate 106
    | .activate 720 | .activate 721 | .activate 722 | .activate 723 | .activate 724 | .activate 738 | .activate 739
    | .activate 804 | .activate 805 | .activate 911 | .activate 912 | .activate 913 => true
    | .activate id => (id >= 120 && id <= 123) || (id >= 130 && id <= 149)
    | .key 0x1b _ .pressed | .key 0xff1b _ .pressed => st.modal != .none || st.sidePanelOpen
    | _ => false
  if !actionChanged && composer == st.composer then return (st, none)
  else
    -- Only the transcript has a fixed bottom composer. Other screens can center
    -- the editor; without its layout bounds use the full viewport.
    let dmg := if composer != st.composer && st.screen == .missionTranscript then composerDamageRect scale120 viewport st.sidebarWidth else viewport
    let next :=
      if next.liveData && next.openMission.isSome && next.screen != .missionTranscript && next.screen != .missionSplitDiff then
        resetSelection next none
      else next
    return (next, Damage.add none dmg)

/-- Menu rows are resolved against the clicked mission, independently of the transcript selection. -/
structure MissionMenuRow where
  id : Nat
  label : String
  icon : String
  action : Option LiveWrite := none
  separatorBefore : Bool := false
  value : String := ""
  deriving Repr, Inhabited

def currentSettings (st : DesktopState) (mid : String) : LaunchSettings :=
  match st.missionCards.find? (·.missionId == mid) with
  | some c => { machine := c.machine, backend := c.backend, model := c.model, effort := c.effort,
                permission := if c.permissionMode.isEmpty then "supervised" else c.permissionMode }
  | none => st.draftSettings

def catalogDestination (st : DesktopState) (mid : String) : String :=
  let machine := (currentSettings st mid).machine
  if machine.isEmpty && st.fleetMachines.any (·.machineId == "core") then "core" else machine

def destinationCatalog (st : DesktopState) (mid : String) : List CatalogModel :=
  let native := match st.nativeCatalog with
    | some (machine, rows) => if machine == catalogDestination st mid then rows else []
    | none => []
  st.catalog ++ native

/-- A successful destination refresh can invalidate a new draft's explicit choice.
    Existing mission settings remain Core-owned. -/
def applyNativeCatalog (st : DesktopState) (machine : String) (rows : List CatalogModel) : DesktopState :=
  let draft := st.draftSettings
  let missing := st.missionMenu.any (·.mission.isEmpty) && catalogDestination st "" == machine &&
    draft.backend == "antigravity" && !draft.model.isEmpty && !rows.any (·.model == draft.model)
  { st with nativeCatalog := some (machine, rows), draftSettings := if missing then { draft with model := "" } else draft }

def nativeCatalogRequest (st : DesktopState) : Option String := do
  let menu ← st.missionMenu
  guard (st.nativeHarnessAvailable && menu.nativeCatalogResult.isNone && (menu.page == .picker .backend ||
    (menu.page == .picker .model && (currentSettings st menu.mission).backend == "antigravity")))
  let machine := catalogDestination st menu.mission
  guard (!machine.isEmpty)
  return machine

def settingChoices (st : DesktopState) (mid : String) (field : SettingField) : List (String × String) :=
  let values := currentSettings st mid
  match field with
  | .machine =>
    let localMachines := st.fleetMachines.filter (·.machineId == "core")
    (if localMachines.isEmpty then [] else [("", "Default machine")]) ++ (localMachines.map fun m => (m.machineId, m.name)) ++ st.launchMachines.getD []
  | .backend => ((destinationCatalog st mid).map fun c => (c.backend, c.harnessName)).eraseDups
  | .model => ((destinationCatalog st mid).filter (·.backend == values.backend)).map fun c => (c.model, c.modelName)
  | .effort =>
    let levels := if values.backend == "antigravity" then ["low", "medium", "high"]
      else if ["claudecode", "codex"].contains values.backend then ["low", "medium", "high", "xhigh", "max"] else []
    [("", "Default effort")] ++ levels.map fun l => (l,l)
  | .permission => [("supervised","Supervised"), ("acceptEdits","Auto-edit"), ("auto","Auto"), ("bypassPermissions","Bypass permissions")]

def settingTrigger (id : Nat) : Option SettingField :=
  match id with
  | 720 => some .machine | 721 => some .backend | 722 => some .model
  | 723 => some .effort | 724 => some .permission | _ => none

private def chooseSetting (st : DesktopState) (mid : String) (field : SettingField) (value : String) : DesktopState :=
  let prev := currentSettings st mid
  let next := match field with
    | .machine => { prev with machine := value, model := if prev.backend == "antigravity" && prev.machine != value then "" else prev.model }
    | .backend =>
      let model := (((destinationCatalog st mid).find? (·.backend == value)).map (·.model)).getD ""
      { prev with backend := value, effort := "", permission := "supervised", model }
    | .model => { prev with model := value }
    | .effort => { prev with effort := value }
    | .permission => { prev with permission := value }
  if mid.isEmpty then
    { st with missionMenu := none, draftSettings := next,
              draftDirectory := if prev.machine == next.machine then st.draftDirectory else "" }
  else { st with missionMenu := none, writeRequest := some (.settings mid field next) }

private def selectableRow (r : ChromeSidebarRow) := r.kind == "mission" || r.kind == "project"

def missionDisclosureId (widgetId : Nat) : Nat := 4000000 + widgetId

def draftProjectPickerId : Nat := 738
def draftDirectoryPickerId : Nat := 739

def projectNewAgentId (widgetId : Nat) : Nat := 5000000 + widgetId

/-- A disclosure shares its row's hover background. Section headings and
the scroll container have no hover background. -/
def DesktopState.sidebarHoverRow (st : DesktopState) (hit : Option WidgetId) : Option WidgetId := do
  let id ← hit
  let rowId := if id >= projectNewAgentId 0 then id - projectNewAgentId 0
    else if id >= missionDisclosureId 0 then id - missionDisclosureId 0 else id
  let row ← st.sidebarRows.find? (·.widgetId == rowId)
  if ["nav", "project", "mission", "footer"].contains row.kind then some rowId else none

def DesktopState.cloudProjects (st : DesktopState) : List ChromeSidebarRow :=
  st.sidebarRows.filter (·.kind == "project")

def DesktopState.cloudSelectedProject (st : DesktopState) : Option ChromeSidebarRow :=
  if st.cloudProject.isEmpty then st.cloudProjects.head?
  else st.cloudProjects.find? (·.rowId == st.cloudProject)

def DesktopState.cloudCanCreate (st : DesktopState) : Bool :=
  st.screen == .cloud && st.cloudMission.isEmpty && st.cloudLines.isSome &&
    !st.cloudAccounts.isEmpty && st.cloudSelectedProject.isSome

def DesktopState.cloudAllows (st : DesktopState) (action : String) : Bool :=
  st.screen == .cloud && !st.cloudMission.isEmpty && st.cloudLines.isSome && st.cloudActions.contains action

/-- Empty mission ID denotes a passive account, status or conversation line. -/
def DesktopState.cloudItems (st : DesktopState) : List (String × String) := Id.run do
  let inventory := (st.cloudLines.getD []).map fun t => ("", t)
  if !st.cloudMission.isEmpty then return inventory
  let conversations := st.missionCards.filter (·.backend.startsWith "cloud_")
  return inventory ++ conversations.map fun c => (c.missionId, "Open · " ++ c.title)

def DesktopState.hoverTarget (st : DesktopState) (hit : Option WidgetId) : Option WidgetId := do
  if hit == some voiceLanguageId || hit == some voiceButtonId || hit == some voiceCancelId then return ← hit
  let id ← hit
  if st.screen == .missionTranscript && id == loadOlderTurnsId then some id
  else if st.screen == .settingsGeneral && (id == accountFormId || id == settingsThemeId) then some id
  else if st.screen == .machinesFleet && id >= liveMachineWidgetId 0 && id < 600000 then some id
  else if st.screen == .cloud && id >= 960 && id < 972 then some id
  else if st.screen == .resources && id >= 945 && id < 960 then some id
  else if st.screen == .inference && id >= inferenceTabAccountsId then some id else st.sidebarHoverRow hit

def DesktopState.sidebarHoverDamage (st : DesktopState) (regions : List (WidgetId × Rect)) (scale : Nat)
    (previous next : Option WidgetId) : Damage := Id.run do
  if previous == next then return none
  let a := st.hoverTarget previous
  let b := st.hoverTarget next
  let plusChanged := previous.any (· >= projectNewAgentId 0) != next.any (· >= projectNewAgentId 0)
  if a == b && !plusChanged then return none
  let mut damage : Damage := none
  for id in [a, b] do
    if let some widget := id then
      if let some (_, rect) := regions.find? (·.1 == widget) then
        damage := Damage.add damage (roundRectOut scale rect)
  return damage

private def missionBranchRows (rows : Array ChromeSidebarRow)
    (cards : Std.HashMap Nat MissionSummaryCard) (expanded : List String) : Array ChromeSidebarRow := Id.run do
  let mut parents : Std.HashMap String String := {}
  let ids := rows.foldl (fun (acc : Std.HashSet String) row => acc.insert row.rowId) {}
  for row in rows do
    if let some card := cards.get? row.widgetId then
      let launch := if card.parentMissionId == card.forkSource then "" else card.parentMissionId
      let parent := "mission:" ++ (if launch.isEmpty then card.callbackParentMissionId else launch)
      if ids.contains parent && parent != row.rowId then
        parents := parents.insert row.rowId parent
  -- Detach every member of a legacy cycle. Once a path has been checked,
  -- another branch can stop there even when a long chain shares that path.
  let mut checked : Std.HashSet String := {}
  for row in rows do
    if !checked.contains row.rowId then
      let mut path : Array String := #[]
      let mut positions : Std.HashMap String Nat := {}
      let mut id := row.rowId
      for _ in [:rows.size + 1] do
        if id.isEmpty || checked.contains id then break
        if let some start := positions.get? id then
          for member in path.extract start path.size do
            parents := parents.erase member
          break
        positions := positions.insert id path.size
        path := path.push id
        id := parents.getD id ""
      for member in path do checked := checked.insert member
  let mut children : Std.HashMap String (Array ChromeSidebarRow) := {}
  for row in rows do
    let parent := parents.getD row.rowId ""
    children := children.insert parent ((children.getD parent #[]).push row)
  -- Walk the forest once. Hidden descendants still contribute to a closed
  -- controller's launched-work count, as they do in the WebKit tree.
  let mut bottomUp := []
  let mut pending := (children.getD "" #[]).toList.map (fun row => (row, "", 0, true))
  for _ in [:rows.size] do
    let (row, parent, depth, shown) :: rest := pending | break
    bottomUp := (row, parent, depth, shown) :: bottomUp
    let showChildren := shown && expanded.contains row.rowId
    let nested := children.getD row.rowId #[]
    pending := nested.toList.map (fun child => (child, row.rowId, depth + 1, showChildren)) ++ rest
  let mut totals : Std.HashMap String Nat := {}
  let mut visible := []
  for (row, parent, depth, shown) in bottomUp do
    let launched := totals.getD row.rowId 0
    let card := cards.get? row.widgetId
    let archived := row.status == "acknowledged" || card.any (·.archiveTag)
    if archived && launched == 0 then
      visible := { row with archiveOnly := true } :: visible
      continue
    if !parent.isEmpty then
      totals := totals.insert parent (totals.getD parent 0 + launched + 1)
    if shown then
      visible := { row with depth, badge := launched } :: visible
  return visible.toArray

/-- Keep the complete roster for updates and context actions. Only the visible
    projection participates in rendering and shift-range selection. -/
def DesktopState.visibleProjectRows (st : DesktopState) : List ChromeSidebarRow := Id.run do
  let projects := st.sidebarRows.filter (·.kind == "project")
  if !st.hasLiveConnection then return st.sidebarRows
  let cards := st.missionCards.foldl (fun (index : Std.HashMap Nat MissionSummaryCard) card =>
    index.insert card.widgetId card) {}
  let projectOf := fun id => ((cards.get? id).map (·.project)).getD ""
  let mut active := #[]
  let mut archived := #[]
  let memberships := Std.HashMap.ofList (st.projectMemberships.map fun (slug, ids) => (slug, Std.HashSet.ofList ids))
  for row in st.sidebarRows do
    if row.kind == "mission" then
      let project := projectOf row.widgetId
      let membership := memberships.get? (if project.isEmpty then "default" else project)
      let mid := (row.rowId.drop 8).toString
      if st.openMission == some mid || membership.all (·.contains mid) then active := active.push row
      else if row.status == "acknowledged" || (cards.get? row.widgetId).any (·.archiveTag) then
        archived := archived.push { row with archiveOnly := true }
  let mut grouped : Std.HashMap String (Array ChromeSidebarRow) := {}
  let projectKeys := Std.HashSet.ofList (projects.map (fun row => (row.rowId.drop 8).toString))
  let mut unassigned := #[]
  let mut slug := ""
  for row in missionBranchRows active cards st.expandedMissions do
    if row.archiveOnly then
      archived := archived.push row
      continue
    if row.depth == 0 then
      let project := projectOf row.widgetId
      slug := if project.isEmpty then "default" else project
    if projectKeys.contains slug then
      grouped := grouped.insert slug ((grouped.getD slug #[]).push { row with depth := row.depth + 1 })
    else
      unassigned := unassigned.push row
  let mut visible := (st.sidebarRows.filterMap fun row =>
    if row.rowId == "nav:inbox" then
      if st.inboxEnabled then some { row with badge := st.inboxItems.length } else none
    else if row.kind == "project" || row.kind == "mission" || row.rowId == "section:missions" then none
    else some row).toArray
  for project in projects do
    let key := (project.rowId.drop 8).toString
    visible := visible.push project
    if st.expandedProjects.contains key then
      visible := visible ++ grouped.getD key #[]
  visible := visible ++ unassigned
  return (visible ++ archived).toList

/-- Rows that participate in the sidebar hierarchy connectors (`project`, `folder`, `mission`, `file`).
    Placeholder rows (`empty`) and `section` headers never draw branch connectors or parent stems. -/
def isSidebarTreeRow (r : ChromeSidebarRow) : Bool :=
  r.kind == "project" || r.kind == "folder" || r.kind == "mission" || r.kind == "file"

/-- Connector geometry follows visible preorder, independently of the selected row. -/
def sidebarTreeBranches (rows : List ChromeSidebarRow) :
    List (ChromeSidebarRow × Bool × Bool × List Nat) := Id.run do
  let mut siblings : List Nat := []
  let mut nextDepth := 0
  let mut marked := []
  for row in rows.reverse do
    if !isSidebarTreeRow row then
      if row.kind == "section" then
        siblings := []
        nextDepth := 0
      marked := (row, true, false) :: marked
    else
      let depth := row.depth
      siblings := siblings.filter (· ≤ depth)
      marked := (row, !siblings.contains depth, decide (nextDepth > depth)) :: marked
      if !siblings.contains depth then siblings := depth :: siblings
      nextDepth := depth
  let mut rails : List Nat := []
  let mut result := #[]
  for (row, last, children) in marked do
    if row.kind == "section" then
      rails := []
    else
      rails := rails.filter (· < row.depth)
    result := result.push (row, last, children, rails.map (row.depth - ·))
    if isSidebarTreeRow row && row.depth > 0 && !last then rails := row.depth :: rails
  return result.toList

def toggleSelection (st : DesktopState) (row : ChromeSidebarRow) (extend : Bool)
    (additive : Bool := false) : DesktopState := Id.run do
  if extend then
    let visible := st.visibleProjectRows.filter (fun r => selectableRow r && (st.archivesOpen || !r.archiveOnly))
    let ids := visible.map (·.rowId)
    let anchor := ((st.selectionAnchor.filter ids.contains).orElse fun _ =>
      (visible.find? (·.selected)).map (·.rowId)).getD row.rowId
    let a := ids.idxOf anchor
    let b := ids.idxOf row.rowId
    if b < ids.length then
      let range := (ids.drop (min a b)).take ((max a b) - (min a b) + 1)
      let rows := if additive then (st.multiRows ++ range).eraseDups else range
      return { st with multiRows := rows, selectionAnchor := some anchor }
  let rows := if st.multiRows.contains row.rowId then st.multiRows.filter (· != row.rowId) else row.rowId :: st.multiRows
  return { st with multiRows := rows, selectionAnchor := some row.rowId }

/-- Context-clicks outside an explicit selection discard its targets and range anchor. -/
def contextSelection (st : DesktopState) (rowId : String) : DesktopState :=
  if st.multiRows.isEmpty || st.multiRows.contains rowId then st
  else { st with multiRows := [], selectionAnchor := none }

def missionMenuRows (st : DesktopState) (menu : MissionMenu) : List MissionMenuRow := Id.run do
  if menu.page == .draftDirectory then
    let path := menu.draft.displayText
    let valid := path.isEmpty || path.startsWith "/"
    let children : List MissionMenuRow := (menu.directoryRows.getD []).mapIdx fun i (full, name) =>
      { id := 2000000 + i, label := name, value := full, icon := "folder" }
    let notice : List MissionMenuRow := if menu.listingFailed then
      [{ id := 729, label := "Folder listing unavailable", icon := "folder" }] else []
    return [{ id := 1, label := if path.isEmpty then "Absolute folder path" else path, icon := "folder" },
      { id := if valid then 716 else 729, label := if path.isEmpty then "Use default folder" else if valid then "Use this folder" else "Enter an absolute path", icon := "check" }] ++ children ++ notice
  if menu.page == .draftProject then
    return (st.sidebarRows.filter (·.kind == "project")).mapIdx fun i p =>
      { id := 2000000 + i, label := p.title, value := (p.rowId.drop 8).toString,
        icon := if p.rowId == "project:" ++ st.draftProject then "check" else "folder" }
  if let .picker field := menu.page then
    let choices := settingChoices st menu.mission field
    if st.catalogLoading && (field == .backend || field == .model) then
      return [{ id := 729, label := "Loading choices…", icon := "list" }]
    let rows : List MissionMenuRow := choices.mapIdx fun i (value, label) => { id := 2000000 + i, label, icon := "list", value }
    if field == .machine && st.launchMachines.isNone then
      return rows ++ [{ id := 729, label := if st.launchMachinesFailed then "Could not load remote machines. Reopen to retry." else "Loading remote machines…", icon := "list" }]
    if (nativeCatalogRequest st).isSome then
      return rows ++ [{ id := 729, label := "Checking Antigravity models…", icon := "list" }]
    if menu.nativeCatalogResult == some false then
      return rows ++ [{ id := 729, label := "Antigravity unavailable. Reopen to retry.", icon := "list" }]
    if rows.isEmpty then return [{ id := 719, label := "No available choices", icon := "list" }]
    return rows
  let clear : MissionMenuRow := { id := 727, label := "Clear selection", icon := "close", separatorBefore := true }
  if menu.mixed then return [{ id := 729, label := "No shared actions", icon := "list" }, clear]
  if menu.targets.length > 1 then
    if menu.page == .confirmDelete then
      return [{ id := 715, label := "Cancel", icon := "back" },
        { id := 728, label := s!"Delete {menu.targets.length} selected missions", icon := "close", action := some (.bulk "delete" menu.targets "") }]
    if menu.page == .destinations then
      return [{ id := 715, label := "Move to", icon := "back" }] ++ (st.sidebarRows.filter (·.kind == "project")).mapIdx fun i p =>
        { id := 2000000 + i, label := p.title, icon := "folder", action := some (.bulk "move" menu.targets (p.rowId.drop 8).toString) }
    let archived := st.missionCards.filter fun c => menu.targets.contains c.missionId && c.isArchived
    let restore := archived.map (·.missionId)
    let archive := menu.targets.filter fun id => !restore.contains id
    let move : List MissionMenuRow := if st.sidebarRows.any (·.kind == "project") then
      [{ id := 711, label := s!"Move {menu.targets.length} agents to", icon := "folder" }] else []
    return move ++ (if archive.isEmpty then [] else [{
      id := 712, label := s!"Archive {archive.length} conversations", icon := "archive",
      action := some (.bulk "archive" archive "") }]) ++ (if restore.isEmpty then [] else
      [{ id := 725, label := s!"Restore {restore.length} conversations", icon := "archive", action := some (.bulk "restore" restore "") }]) ++
      [{ id := 726, label := s!"Delete {menu.targets.length} agents…", icon := "close", separatorBefore := true }, clear]
  let card? := st.missionCards.find? (·.missionId == menu.mission)
  let currentProject := (card?.map (·.project)).getD ""
  let projects := st.sidebarRows.filter fun r => r.kind == "project" && r.rowId != "project:" ++ currentProject
  if menu.page == .settings then
    let v := currentSettings st menu.mission
    let navigation : List MissionMenuRow := if menu.trigger == 714 then [] else [{ id := 715, label := "Mission settings", icon := "back" }]
    let machine : List MissionMenuRow := if menu.mission.isEmpty then
      [{ id := 720, label := "Machine · " ++ (if v.machine.isEmpty then "Choose machine" else v.machine), icon := "nav:machines" }] else []
    return navigation ++ machine ++ [
      { id := 721, label := "Harness · " ++ v.backend, icon := "list" },
      { id := 722, label := "Model · " ++ (if v.model.isEmpty then "Default" else v.model), icon := "s:models" }] ++
      (if ["codex", "antigravity", "claudecode"].contains v.backend then
        [{ id := 723, label := "Effort · " ++ (if v.effort.isEmpty then "Default" else v.effort), icon := "list" }] else []) ++
      (if v.backend == "claudecode" then
        [{ id := 724, label := "Permissions · " ++ v.permission, icon := "nav:settings" }] else []) ++
      (if menu.trigger == 714 || projects.isEmpty then [] else [{ id := 711, label := "Move to", icon := "folder", separatorBefore := true }])
  let some card := card? | return []
  match menu.page with
  | .picker _ | .confirmDelete | .draftProject | .draftDirectory => return []
  | .actions =>
    return [{ id := 710, label := "Rename…", icon := "rename" }] ++
      (if projects.isEmpty then [] else [{ id := 711, label := "Move to", icon := "folder" }]) ++
      [{ id := 712, label := if card.isArchived then "Restore" else "Archive", icon := "archive",
         action := some (if card.isArchived then .restore card.missionId else .archive card.missionId) },
       { id := 713, label := "Copy mission ID", icon := "copy", action := some (.copyId card.missionId), separatorBefore := true },
       { id := 714, label := "Mission settings", icon := "nav:settings" }]
  | .destinations =>
    return [{ id := 715, label := "Move to", icon := "back" }] ++ projects.mapIdx fun i p =>
      { id := 2000000 + i, label := p.title, icon := "folder",
        action := some (.move card.missionId (p.rowId.drop 8).toString) }
  | .rename =>
    return [{ id := 1, label := menu.draft.displayText, icon := "rename" },
      { id := 716, label := "Save", icon := "check", action := some (.rename card.missionId menu.draft.text) }]
  | .settings => return []

def menuFocusChange (before after : DesktopState) : Option Nat :=
  match before.missionMenu, after.missionMenu with
  | some old, none => some old.trigger
  | old, some menu =>
    let fleetLoaded := menu.page == .picker .machine && before.launchMachines.isNone && after.launchMachines.isSome
    if !fleetLoaded && old.all (·.nativeCatalogResult == menu.nativeCatalogResult) && before.catalogLoading == after.catalogLoading && old.any (fun m => m.page == menu.page && m.highlighted == menu.highlighted && m.trigger == menu.trigger) then none
    else ((missionMenuRows after menu)[menu.highlighted]?).map (·.id)
  | _, _ => none

/-- Default focusable widget on `st.screen`, respecting `st.sidebarHidden` and live connection state
    so `desktopFocusChange` never targets an unrendered sidebar item or unrendered composer. -/
def screenDefaultFocus (st : DesktopState) : Nat :=
  let sidebarFallback (sidebarId : Nat) : Nat :=
    if st.sidebarHidden then sidebarToggleId else sidebarId
  match st.screen with
  | .controlEmpty | .controlPopulated | .searchDialog | .newMissionDialog | .toastNotifications =>
    if !st.liveData || st.hasLiveConnection then 1 else sidebarFallback 101
  | .missionTranscript | .missionSplitDiff => 1
  | .settingsGeneral => if st.liveData then accountFormId else settingsTabAccountId
  | .machinesFleet => if st.liveData then sidebarFallback 112 else fleetLocalId
  | .inference => if st.accountRoutePage.isSome then providersBackId else sidebarFallback 113
  | .cloud => if !st.cloudMission.isEmpty then 963 else sidebarFallback 111
  | .resources => sidebarFallback 114
  | .inbox => if !st.inboxAvailable || st.inboxItems.isEmpty then sidebarFallback 102 else 940

/-- Opening a live draft gives the editor keyboard focus even when New Agent
    was invoked while the empty draft screen was already visible. -/
def desktopFocusChange (before after : DesktopState) (ev : Event) : Option Nat :=
  let sidebarFallback (sidebarId : Nat) : Nat :=
    if after.sidebarHidden then sidebarToggleId else sidebarId
  if before.voicePhase != .idle && before.voicePhase != after.voicePhase && after.voiceDraft then some 1
  else if !(before.modal matches .searchPalette _) && (after.modal matches .searchPalette _) then some 701
  else if let .searchPalette a := after.modal then
    let returnToSearchInput : Bool :=
      (match before.modal with | .searchPalette b => !b.query.isEmpty && a.query.isEmpty | _ => false) ||
      (match ev with
        | .activate id =>
          [searchClearId, searchTabAllId, searchTabUserId, searchTabAssistantId,
           searchTabTitlesId, searchTabToolsId, searchProjectFilterId,
           searchTimeFilterId, searchSortOrderId].contains id ||
          a.items.any (·.widgetId == id)
        | _ => false)
    if returnToSearchInput then some a.inputWidgetId else none
  else if (before.modal matches .searchPalette _) && !(after.modal matches .searchPalette _) then
    some (screenDefaultFocus after)
  else if let some target := menuFocusChange before after then some target
  else if before.screen == .inference && after.screen == .inference then
    match before.accountRoutePage, after.accountRoutePage with
    | none, some _ => some providersBackId
    | some page, none => ((after.providers.getD []).findIdx? (·.id == page.account.id)).map providerSettingsId
    | _, _ => none
  else if after.screen == .settingsGeneral && before.screen != after.screen then
    some (if after.liveData then accountFormId else settingsTabAccountId)
  else if after.screen == .machinesFleet && before.screen != .machinesFleet then
    some (if after.liveData then sidebarFallback 112 else fleetLocalId)
  else if after.screen == .inference && before.screen != .inference then some (sidebarFallback 113)
  else if after.screen == .cloud && before.screen != .cloud then some (if !after.cloudMission.isEmpty then 963 else sidebarFallback 111)
  else if after.screen == .cloud && before.cloudMission != after.cloudMission then some (if after.cloudMission.isEmpty then sidebarFallback 111 else 963)
  else if after.screen == .resources && before.screen != .resources then some (sidebarFallback 114)
  else if after.screen == .resources && after.resourceRows.isSome && before.resourcePage != after.resourcePage then
    some (if before.resourcePage < after.resourcePage then 947 else 946)
  else if after.screen == .inbox && before.screen != .inbox then some (if !after.inboxAvailable || after.inboxItems.isEmpty then sidebarFallback 102 else 940)
  else if after.hasLiveConnection && after.missionMenu.isNone &&
      (after.screen == .controlEmpty || after.screen == .controlPopulated) then
    let shortcut := match ev with
      | .key key mods .pressed => (key == 0x6e || key == 0x4e) && mods &&& 0x0a != 0
      | .activate 101 => true
      | _ => false
    if !before.hasLiveConnection || shortcut || before.screen != after.screen || before.draftProject != after.draftProject then some 1 else none
  else none

private def stepMissionMenu (st : DesktopState) (menu : MissionMenu) (ev : Event) (viewport : Rect) :
    DesktopState × Damage := Id.run do
  let update := fun m => ({ st with missionMenu := some m }, some viewport)
  let close := ({ st with missionMenu := none, imeCursorHidden := false }, some viewport)
  let items := missionMenuRows st menu
  match ev with
  | .scroll _ _ _ dy =>
    if dy == 0 then return (st, none)
    let index := if dy > 0 then min (items.length - 1) (menu.first + 1) else menu.first - 1
    return update { menu with first := index, highlighted := index }
  | .key key _ state =>
    if state == .released then return (st, none)
    if key == 0xff1b then return close
    if key == 0xff52 || key == 0xff54 then
      let i := if key == 0xff52 then menu.highlighted - 1 else min (items.length - 1) (menu.highlighted + 1)
      return update { menu with highlighted := i, first := min i (max menu.first (i - 5)) }
    if key == 0xff51 && menu.page == .destinations then return update { menu with page := .actions, first := 0, highlighted := 1 }
    if key == 0xff53 && menu.page == .actions && (items[menu.highlighted]?.map (·.id)) == some 711 then
      return update { menu with page := .destinations, first := 0, highlighted := 0 }
    return (st, none)
  | .windowFocus false => return close
  | .activate 729 => return (st, none)
  | .activate 719 => return close
  | .activate 727 => return ({ st with missionMenu := none, multiRows := [], selectionAnchor := none }, some viewport)
  | .activate 726 => return update { menu with page := .confirmDelete, first := 0, highlighted := 0 }
  | .activate 710 =>
    let title := (st.missionCards.find? (·.missionId == menu.mission)).map (·.title) |>.getD ""
    return update { menu with page := .rename, first := 0, highlighted := 0, draft := { text := title, cursorOffset := title.length } }
  | .activate 711 => return update { menu with page := .destinations, first := 0, highlighted := 0 }
  | .activate 714 => return update { menu with page := .settings, first := 0, highlighted := 0 }
  | .activate 715 => return update { menu with page := .actions, first := 0, highlighted := 0 }
  | .activate id =>
    let some row := (missionMenuRows st menu).find? (·.id == id) | return (st, none)
    if menu.page == .draftDirectory && id >= 2000000 then
      return update { menu with browsePath := row.value, first := 0, highlighted := 1, directoryRows := none,
                                draft := { text := row.value, cursorOffset := row.value.length } }
    if menu.page == .draftDirectory && id == 716 && menu.draft.imePreeditText.isEmpty then
      let dir := menu.draft.text.trimAscii.toString
      if !dir.isEmpty && !dir.startsWith "/" then return (st, none)
      return ({ st with draftDirectory := dir, missionMenu := none, voicePhase := .idle }, some viewport)
    if menu.page == .draftProject then
      return ({ st with draftProject := row.value, missionMenu := none, voicePhase := .idle }, some viewport)
    if menu.page == .settings then
      if let some field := settingTrigger id then
        let next := { menu with page := .picker field, first := 0, highlighted := 0 }
        if field == .machine then return ({ st with missionMenu := some next, launchMachines := none, launchMachinesFailed := false }, some viewport)
        return update next
    if let .picker field := menu.page then return (chooseSetting st menu.mission field row.value, some viewport)
    let some action := row.action | return (st, none)
    if menu.page == .rename && (menu.draft.text.trimAscii.isEmpty || !menu.draft.imePreeditText.isEmpty) then return (st, none)
    return ({ st with missionMenu := none, writeRequest := some action }, some viewport)
  | .composerReturn false =>
    if menu.page == .draftDirectory then
      let dir := menu.draft.text.trimAscii.toString
      if !menu.draft.imePreeditText.isEmpty || (!dir.isEmpty && !dir.startsWith "/") then return (st, none)
      return ({ st with draftDirectory := dir, missionMenu := none, voicePhase := .idle }, some viewport)
    if menu.page == .rename then
      let some row := items.find? (·.id == 716) | return (st, none)
      let some action := row.action | return (st, none)
      if menu.draft.text.trimAscii.isEmpty || !menu.draft.imePreeditText.isEmpty then return (st, none)
      return ({ st with missionMenu := none, writeRequest := some action }, some viewport)
    return (st, none)
  | _ =>
    if menu.page != .rename && menu.page != .draftDirectory then return (st, none)
    let draft := editComposition menu.draft ev
    if draft == menu.draft then return (st, none)
    let (next, damage) := update { menu with draft }
    return (next.withImeVisibility ev, damage)

def stepDesktopEvent (scale120 : Nat) (viewport : Rect) (st : DesktopState) (ev : Event) :
    DesktopState × Damage := Id.run do
  if st.liveData then
    if st.voiceDraft && st.voiceAvailable && st.missionMenu.isNone then
      if let .activate id := ev then
        if id == voiceCancelId && st.voicePhase != .idle then
          return ({ st with voicePhase := .idle }, some viewport)
        if id == voiceLanguageId && st.voicePicker && st.voicePhase == .idle then
          return ({ st with voicePhase := .choosing, voiceBinding := st.connectionBinding, voiceGeneration := st.voiceGeneration + 1 }, some viewport)
        if id == voiceButtonId then
          match st.voicePhase with
          | .idle => return ({ st with voicePhase := .recording, voiceBinding := st.connectionBinding, voiceGeneration := st.voiceGeneration + 1 }, some viewport)
          | .recording => return ({ st with voicePhase := .finishing }, some viewport)
          | .choosing => return (st, none)
          | .finishing => return ({ st with voicePhase := .idle }, some viewport)
      if let .key 0xff1b _ .pressed := ev then
        if st.voicePhase != .idle then return ({ st with voicePhase := .idle }, some viewport)
    if let .searchPalette spec := st.modal then
      return stepSearchModal viewport st spec ev
    let toggle := match ev with
      | .activate id => id == sidebarToggleId
      | .key key mods .pressed => (key == 0x62 || key == 0x42) && ((mods &&& 0x0f) == 2 || (mods &&& 0x0f) == 8)
      | _ => false
    if toggle && st.missionMenu.isNone then
      return ({ st with sidebarHidden := !st.sidebarHidden }, some viewport)
    let searchShortcut := match ev with
      | .activate id => id == sidebarSearchId
      | .key key mods .pressed => (key == 0x6b || key == 0x4b) && ((mods &&& 0x0f) == 2 || (mods &&& 0x0f) == 8)
      | _ => false
    if searchShortcut && st.missionMenu.isNone && st.hasLiveConnection then
      return (openSearchModal st, some viewport)
    let settings := match ev with
      | .activate 103 => true
      | .key 0x2c mods .pressed => (mods &&& 0x0f) == 2 || (mods &&& 0x0f) == 8
      | _ => false
    if settings then
      let next := resetSelection (pushNavScreen { st with modal := .none, multiRows := [], writeError := "" } .settingsGeneral) none
      return ({ next with sidebarRows := next.sidebarRows.map fun r => { r with selected := r.widgetId == 103 } }, some viewport)
    if st.screen == .settingsGeneral then
      match ev with
      | .text _ | .preedit .. | .imeBatch .. | .composerReturn .. => return (st, none)
      | _ => pure ()
      if let .activate id := ev then
        if id == accountFormId then return ({ st with openAccountForm := true }, some viewport)
        if id == settingsThemeId then
          return ({ st with theme := if st.theme.isDark then orbLightTheme else orbDarkTheme }, some viewport)
    if !st.hasLiveConnection || st.writeRequest.isSome then return (st, none)
    if let .key key mods .pressed := ev then
      if (mods &&& 0x0f) == 2 || (mods &&& 0x0f) == 8 then
        if key == 0x5b then
          return ((stepSharedControls st sidebarBackId).getD st, some viewport)
        if key == 0x5d then
          return ((stepSharedControls st sidebarForwardId).getD st, some viewport)
    if let .key key _ state := ev then
      if [0xffe1,0xffe2,0xffe3,0xffe4,0xffeb,0xffec].contains key then
        let held := st.heldSelectionKeys.filter (· != key)
        return ({ st with heldSelectionKeys := if state == .released then held else key :: held }, none)
      if state == .pressed && (key == 0xff1b || key == 0x1b) && st.missionMenu.isNone && !st.multiRows.isEmpty then
        return ({ st with multiRows := [], selectionAnchor := none }, some viewport)
      if state == .pressed && (key == 0xff1b || key == 0x1b) && st.missionMenu.isNone && st.sidePanelOpen && st.screen == .missionTranscript then
        return ({ st with sidePanelOpen := false }, some viewport)
    if let .windowFocus false := ev then
      return ({ st with missionMenu := none, heldSelectionKeys := [], pressedFleetMachine := none, imeCursorHidden := st.imeCursorHidden && st.missionMenu.isNone }, if st.missionMenu.isSome then some viewport else none)
    if let some menu := st.missionMenu then return stepMissionMenu st menu ev viewport
    if let .activate id := ev then
      if let some next := stepSharedControls st id then
        return (next, some viewport)
      if st.screen == .machinesFleet && id >= liveMachineWidgetId 0 && id < 600000 then
        let idx := id - liveMachineWidgetId 0
        let pressed := st.pressedFleetMachine
        let st := { st with pressedFleetMachine := none }
        if let some m := st.fleetMachines[idx]? then
          let ok := match pressed with
            | some (pIdx, pMid) => pIdx == idx && pMid == m.machineId
            | none =>
              st.paintedFleetMachineIds.isEmpty || st.paintedFleetMachineIds[idx]? == some m.machineId
          if ok then
            return ({ st with selectedMachineId := m.machineId }, some viewport)
          else
            return (st, none)
    if st.cloudCanCreate || st.cloudAllows "send" then
      let draft := match ev with
        | .composerReturn true => editComposition st.cloudDraft (.text "\n")
        | _ => editComposition st.cloudDraft ev
      if draft != st.cloudDraft then
        return ({ st.withImeVisibility ev with
                  cloudDraft := draft, cloudAttempt := if draft.text == st.cloudDraft.text then st.cloudAttempt else "",
                  cloudProject := (st.cloudSelectedProject.map (·.rowId)).getD "" }, some viewport)
    match ev with
    | .text _ | .preedit .. | .imeBatch .. =>
      if st.selectedCard.isNone && st.screen != .controlEmpty && st.screen != .controlPopulated then return (st, none)
    | _ => pure ()
    let navId := match ev with
      | .activate id => id
      | .key key mods .pressed =>
        -- XKB reports modifiers even when the key was held before this window gained focus.
        if mods &&& 0x0a == 0 then 0
        else if key == 0x69 || key == 0x49 then 102
        else if key == 0x32 then 111
        else if key == 0x36 then 114
        else if key == 0x34 then 113
        else if key == 0x33 then 112
        else if key == 0x6e || key == 0x4e then 101 else 0
      | _ => 0
    if navId == 102 && !st.inboxEnabled then return (st, none)
    if [101, 102, 111, 112, 113, 114].contains navId then
      let screen := if navId == 111 then ScreenId.cloud else if navId == 114 then .resources else if navId == 102 then .inbox else if navId == 113 then .inference else if navId == 112 then .machinesFleet else .controlEmpty
      let next := resetSelection (pushNavScreen { st.clearAllPreedit with fleetTopSub := 0, writeError := "", accountRoutePage := none } screen) none
      -- These pages share the New Agent draft. A mission follow-up belongs only to its transcript.
      let sameDraftSession :=
        navId == 101 && st.openMission.isNone &&
        (st.screen == .controlEmpty || st.screen == .controlPopulated) &&
        st.composer.imePreeditText.isEmpty
      let next := if st.openMission.isNone then
          { next with
            composer := cancelComposition st.composer
            imeResetGen := if sameDraftSession then st.imeResetGen else next.imeResetGen }
        else { next with draftProject := "" }
      let next := if navId == 111 then next.openCloud "" else next
      let next := if navId == 114 then { next with resourceRows := none, resourceFlows := [], resourceSummary := none, resourceFailed := false, resourcePage := 0 } else next
      let next := if navId == 113 then { next with providers := none, providerReadFailed := false, routingChains := [], inferenceTab := "accounts" } else next
      return ({ next with sidebarRows := next.sidebarRows.map fun row => { row with selected := row.widgetId == navId } }, some viewport)
    if st.screen == .inference then
      if let some page := st.accountRoutePage then
        if navId == providersBackId || (ev matches .key 0xff1b _ .pressed) then
          return ({ st with accountRoutePage := none, fleetTopSub := page.previousTop, writeError := "" }, some viewport)
        if navId == providersRetryId && page.failed then
          return ({ st with accountRoutePage := some { page with options := none, pending := none, polling := false, failed := false }, writeError := "" }, some viewport)
        if navId >= providerRouteId 0 && navId < routingChainDefaultId 0 && !page.failed && page.pending.isNone then
          if let some row := (page.options.getD [])[navId - providerRouteId 0]? then
            if row.action == "refresh" then
              return ({ st with accountRoutePage := some { page with options := none, polling := false }, writeError := "" }, some viewport)
            if row.action == "vpn" || row.action == "routers" then
              return ({ st with accountRoutePage := some { page with pending := some row, polling := false }, writeError := "" }, some viewport)
      else
        if navId == inferenceTabAccountsId then
          return ({ st with inferenceTab := "accounts", fleetTopSub := 0, writeError := "" }, some viewport)
        if navId == inferenceTabChainsId then
          return ({ st with inferenceTab := "chains", fleetTopSub := 0, writeError := "" }, some viewport)
        if navId >= routingChainDefaultId 0 then
          if st.providerCanAdmin then
            if let some chain := st.routingChains[navId - routingChainDefaultId 0]? then
              if !chain.isDefault then
                return ({ st with writeRequest := some (.chainSetDefault chain.id) }, none)
        if navId >= providerClearHealthId 0 && navId < providerRouteId 0 then
          if st.providerCanAdmin then
            if let some account := (st.providers.getD [])[navId - providerClearHealthId 0]? then
              return ({ st with writeRequest := some (.providerClearHealth account.id) }, none)
        if navId >= providerSettingsId 0 && navId < providerClearHealthId 0 then
          if let some account := (st.providers.getD [])[navId - providerSettingsId 0]? then
            return ({ st with accountRoutePage := some { account, previousTop := st.fleetTopSub }, fleetTopSub := 0, writeError := "" }, some viewport)
        if navId >= providerMoveDownId 0 && navId < providerSettingsId 0 then
          let accounts := st.providers.getD []
          if let some account := accounts[navId - providerMoveDownId 0]? then
            if let some ids := moveProviderPeerIds accounts account false then
              return ({ st with writeRequest := some (.providerReorder ids) }, none)
        if navId >= providerMoveUpId 0 && navId < providerMoveDownId 0 then
          let accounts := st.providers.getD []
          if let some account := accounts[navId - providerMoveUpId 0]? then
            if let some ids := moveProviderPeerIds accounts account true then
              return ({ st with writeRequest := some (.providerReorder ids) }, none)
    if st.screen == .cloud then
      if st.cloudCanCreate then
        let projects := st.cloudProjects
        if navId == 970 then
          return ({ st with cloudAccountIndex := (st.cloudAccountIndex + 1) % st.cloudAccounts.length, cloudAttempt := "" }, some viewport)
        if navId == 971 then
          let index := projects.findIdx (·.rowId == (st.cloudSelectedProject.map (·.rowId)).getD "")
          let some next := projects[(index + 1) % projects.length]? | return (st, none)
          return ({ st with cloudProject := next.rowId, cloudAttempt := "" }, some viewport)
        if navId == 968 || (ev matches .composerReturn false) then
          let some (provider, account, _) := st.cloudAccounts[st.cloudAccountIndex]? | return (st, none)
          let some project := st.cloudSelectedProject | return (st, none)
          let prompt := st.cloudDraft.text.trimAscii.toString
          if prompt.isEmpty || !st.cloudDraft.imePreeditText.isEmpty then return (st, none)
          return ({ st with writeRequest := some (.cloudCreate provider account (project.rowId.drop 8).toString prompt st.cloudAttempt) }, none)
      if st.cloudAllows "send" && (navId == 968 || (ev matches .composerReturn false)) &&
          !st.cloudDraft.text.trimAscii.isEmpty && st.cloudDraft.imePreeditText.isEmpty then
        return ({ st with writeRequest := some (.cloudSend st.cloudMission st.cloudDraft.text st.cloudAttempt) }, none)
      if st.cloudAllows "cancel" && navId == 969 then
        return ({ st with writeRequest := some (.cloudCancel st.cloudMission) }, none)
      let items := st.cloudItems
      if navId == 960 && (st.cloudLines.isSome || st.cloudFailed) then
        return ({ st with cloudLines := none, cloudFailed := false, cloudPage := 0 }, some viewport)
      if !st.cloudMission.isEmpty && (navId == 963 || (ev matches .key 0xff1b 0 .pressed)) then
        return (st.openCloud "", some viewport)
      if navId == 961 || (ev matches .key 0xff55 0 .pressed) then
        return ({ st with cloudPage := st.cloudPage - 1 }, some viewport)
      if navId == 962 || (ev matches .key 0xff56 0 .pressed) then
        return ({ st with cloudPage := min ((items.length - 1) / 4) (st.cloudPage + 1) }, some viewport)
      if navId >= 964 && navId < 968 then
        if let some (mission, _) := items[4 * st.cloudPage + navId - 964]? then
          if !mission.isEmpty then
            return (st.openCloud mission, some viewport)
      if ev matches .composerReturn .. then return (st, none)
    if st.screen == .resources then
      if navId == 945 then
        return ({ st with resourceRows := none, resourceFlows := [], resourceSummary := none, resourceFailed := false, resourcePage := 0 }, some viewport)
      if navId == resourceLensAllId then
        return ({ st with resourceLens := "all", resourcePage := 0 }, some viewport)
      if navId == resourceLensInferenceId then
        return ({ st with resourceLens := "inference", resourcePage := 0 }, some viewport)
      if navId == resourceLensComputeId then
        return ({ st with resourceLens := "compute", resourcePage := 0 }, some viewport)
      if navId >= 955 && navId < 960 then
        let range := resourceRanges.getD (navId - 955) "6h"
        return ({ st with resourceRange := range, resourceRows := none, resourceFlows := [], resourceSummary := none, resourceFailed := false, resourcePage := 0 }, some viewport)
      let rows := filterResourceRowsByLens (st.resourceRows.getD []) st.resourceLens
      if navId == 946 || (ev matches .key 0xff55 0 .pressed) then
        return ({ st with resourcePage := st.resourcePage - 1 }, some viewport)
      if navId == 947 || (ev matches .key 0xff56 0 .pressed) then
        return ({ st with resourcePage := min ((rows.length - 1) / 4) (st.resourcePage + 1) }, some viewport)
      if navId >= 950 && navId < 954 then
        if let some row := rows[4 * st.resourcePage + navId - 950]? then
          if let some card := st.missionCards.find? (fun c => !row.mission.isEmpty && c.missionId == row.mission) then
            return (resetSelection { st with screen := .missionTranscript } (some card), some viewport)
      if ev matches .composerReturn .. then return (st, none)
    if st.screen == .inbox then
      let index := min st.inboxIndex (st.inboxItems.length - 1)
      if navId == 942 || (ev matches .key 0xff52 _ .pressed) then
        return ({ st with inboxIndex := index - 1 }, some viewport)
      if navId == 943 || (ev matches .key 0xff54 _ .pressed) then
        return ({ st with inboxIndex := min (index + 1) (st.inboxItems.length - 1) }, some viewport)
      if navId == 940 || navId == 941 then
        if !st.inboxAvailable then return (st, none)
        let some item := st.currentInboxItem | return (st, none)
        return ({ st with writeRequest := some (.inboxRead item (navId == 940)) }, none)
      match ev with
      | .text _ | .imeBatch .. | .preedit .. | .composerReturn .. => return (st, none)
      | _ => pure ()
    if st.screen == .inference && st.accountRoutePage.isNone && navId >= providerWidgetId 0 && navId < providerMoveUpId 0 then
      if let some account := (st.providers.getD [])[navId - providerWidgetId 0]? then
        return ({ st with writeRequest := some (.providerPreference account.id (!account.userEnabled)) }, none)
    if let .composerReturn shift := ev then
      if st.screen == .inference || st.screen == .machinesFleet then return (st, none)
      if !st.composer.imePreeditText.isEmpty then return (st, none)
      if shift then return stepDesktopInput scale120 viewport st (.text "\n")
      if st.composer.isRunning && !st.unconfirmedSend.any (·.2 == st.composer.text) then return (st, none)
    let activation := match ev with
      | .activate id => some id
      | .composerReturn false => some 2
      | _ => none
    if let some id := activation then
      if id >= missionDisclosureId 0 then
        if let some row := st.sidebarRows.find? (fun r => r.kind == "mission" && missionDisclosureId r.widgetId == id) then
          let expanded := if st.expandedMissions.contains row.rowId then
              st.expandedMissions.erase row.rowId else row.rowId :: st.expandedMissions
          return ({ st with expandedMissions := expanded }, some viewport)
      if let some row := st.sidebarRows.find? (fun r => r.widgetId == id && selectableRow r) then
        if !st.heldSelectionKeys.isEmpty then
          let isShift := fun (key : UInt32) => key == 0xffe1 || key == 0xffe2
          let extend := st.heldSelectionKeys.any isShift
          let additive := st.heldSelectionKeys.any (fun key => !isShift key)
          return (toggleSelection st row extend additive, some viewport)
      if let some project := st.sidebarRows.find? (fun r => r.widgetId == id && r.kind == "project") then
        let slug := (project.rowId.drop 8).toString
        let expanded := if st.expandedProjects.contains slug then st.expandedProjects.erase slug else slug :: st.expandedProjects
        return ({ st with expandedProjects := expanded }, some viewport)
      if id >= projectNewAgentId 0 then
        if let some project := st.sidebarRows.find? (fun r => r.kind == "project" && projectNewAgentId r.widgetId == id) then
          let next := resetSelection { st with screen := .controlEmpty, draftProject := (project.rowId.drop 8).toString, writeError := "" } none
          return (next, some viewport)
      if id == 914 then return ({ st with writeError := "" }, some viewport)
      if id == 730 then return ({ st with archivesOpen := !st.archivesOpen }, some viewport)
      if id == loadOlderTurnsId && st.canLoadOlderHistory then
        return (requestOlderHistory st, some (transcriptDamageRect scale120 viewport st.sidebarWidth))
      if id == 2 && st.selectedCard.isNone then
        if (st.screen == .controlEmpty || st.screen == .controlPopulated) &&
            !st.composer.text.trimAscii.isEmpty && st.composer.imePreeditText.isEmpty then
          if st.draftSettings.backend == "antigravity" && st.draftSettings.model.isEmpty then
            return ({ st with writeError := "Choose an Antigravity model for this machine." }, some viewport)
          return ({ st with voicePhase := .idle, writeRequest := some .create }, none)
        return (st, none)
      if id == 2 || id == 106 then
        let some card := st.selectedCard | return (st, none)
        let request := if id == 106 then
            if st.composer.isRunning then none else some (.archive card.missionId)
          else if st.unconfirmedSend.any (·.2 == st.composer.text) && st.composer.imePreeditText.isEmpty then
            some (.send card.missionId st.composer.text)
          else if st.composer.isRunning then some (.stop card.missionId)
          else if st.composer.imePreeditText.isEmpty && !st.composer.text.trimAscii.isEmpty then
            some (.send card.missionId st.composer.text)
          else none
        return ({ st with writeRequest := request }, none)
      if let some card := st.missionCards.find? (·.widgetId == id) then
        let cleared := { st with multiRows := [] }
        if st.openMission == some card.missionId then
          return ({ cleared with selectionAnchor := some ("mission:" ++ card.missionId) }, some viewport)
        return (resetSelection (pushNavScreen cleared .missionTranscript (some card.missionId)) (some card), some viewport)
  return stepDesktopInput scale120 viewport st ev

/-- Queue a streamed text delta without requesting a redraw. The next display tick flushes all
queued deltas together, using the coalescer proved in `Orb.Stream`. -/
def enqueueStreamDelta (st : DesktopState) (delta : String) : DesktopState :=
  { st with stream := st.stream.pushDelta delta }

/-- Compatibility name for callers that already use the reducer vocabulary. -/
abbrev pushStreamDelta := enqueueStreamDelta

/-- The committed streamed text in display order. -/
def streamedText (st : DesktopState) : String :=
  String.intercalate "" st.stream.shown

/-- Flush one display frame of streamed text. Empty frames are true no-ops; a burst of deltas
produces one transcript damage rectangle and one coalescer render. -/
def flushStreamFrame (scale120 : Nat) (viewport : Rect) (st : DesktopState) : DesktopState × Damage :=
  let stream' := st.stream.flushFrame
  if stream'.renders == st.stream.renders then
    (st, none)
  else
    ({ st with stream := stream' }, Damage.add none (transcriptDamageRect scale120 viewport st.sidebarWidth))

/-- Queue and flush a batch at the display boundary. This is the native adapter for the
`Orb.Stream.Coalescer` contract: N deltas become one visible frame. -/
def applyStreamFrame (scale120 : Nat) (viewport : Rect) (st : DesktopState)
    (deltas : List String) : DesktopState × Damage :=
  let queued := deltas.foldl pushStreamDelta st
  flushStreamFrame scale120 viewport queued

/-- RemoteDispatch emits cumulative content, including authoritative corrections. An empty
replacement is a turn boundary: the finished turn moves to `liveTurns` so the transcript keeps
earlier assistant turns instead of dropping them. -/
def applyLiveText (scale : Nat) (viewport : Rect) (st : DesktopState) (mission text : String) :
    DesktopState × Damage :=
  if !st.liveData || st.screen != .missionTranscript || st.openMission != some mission || streamedText st == text then
    (st, none)
  else
    -- Even an empty replacement is a real frame (turn boundary).
    let liveTurns :=
      if text.isEmpty && !(streamedText st).isEmpty then st.liveTurns ++ [streamedText st]
      else st.liveTurns
    flushStreamFrame scale viewport { st with liveTurns, stream := { st.stream with shown := [], pending := [text] } }

def transcriptTextWidth (mainW : SubPx) : SubPx :=
  min (pxToSub 748) (mainW - pxToSub 48) - pxToSub 40

/-- First widget id of the reserved live-diagram band (16 ids per diagram). -/
def liveDiagramBandBase : Nat := 9311
/-- Number of widget ids reserved per rendered diagram. -/
def liveDiagramStride : Nat := 16

/-- Split live text into `(isMermaidFence, content)` segments in source order. An unclosed
fence stays prose until its closing line arrives, matching the current plain-text behavior. -/
def splitMermaidFences (src : String) : List (Bool × String) := Id.run do
  let mut segs : Array (Bool × String) := #[]
  let mut inFence := false
  let mut fenceBuf : Array String := #[]
  let mut proseBuf : Array String := #[]
  for line in src.splitOn "\n" do
    let t := mermaidTrim line
    if !inFence && t.startsWith "```mermaid" then
      if !proseBuf.isEmpty then
        segs := segs.push (false, String.intercalate "\n" proseBuf.toList)
        proseBuf := #[]
      inFence := true
      fenceBuf := #[]
    else if inFence && t == "```" then
      segs := segs.push (true, String.intercalate "\n" fenceBuf.toList)
      inFence := false
      fenceBuf := #[]
    else if inFence then
      fenceBuf := fenceBuf.push line
    else
      proseBuf := proseBuf.push line
  if inFence then
    proseBuf := proseBuf ++ #["```mermaid"] ++ fenceBuf
  if !proseBuf.isEmpty then
    segs := segs.push (false, String.intercalate "\n" proseBuf.toList)
  return segs.toList

/-- Markdown-lite inline span kinds. -/
private inductive MdKind where
  | plain | bold | italic | code | link

/-- Style for one markdown-lite span: emphasis without a dedicated italic face uses the
secondary tone, links use the accent, code uses the mono face. -/
private def mdKindStyle (theme : Theme) : MdKind → TextStyle
  | .plain => { (Theme.bodyText theme) with color := theme.palette.textPrimary }
  | .bold => { (Theme.bodyText theme) with color := theme.palette.textPrimary, weight := 700 }
  | .italic => { (Theme.bodyText theme) with color := theme.palette.textSecondary, weight := 500 }
  | .code => { (Theme.codeText theme) with color := theme.palette.textPrimary }
  | .link => { (Theme.bodyText theme) with color := theme.palette.accent, weight := 500 }

/-- First index of `c` at or after `n` in `xs`. -/
private partial def mdFindFrom (c : Char) (n : Nat) : List Char → Option Nat
  | [] => none
  | x :: rest => if x == c then some n else mdFindFrom c (n + 1) rest

/-- First index at or after `n` where the pair `a b` occurs in `xs`. -/
private partial def mdFindSeq (a b : Char) (n : Nat) : List Char → Option Nat
  | x :: y :: rest =>
    if x == a && y == b then some n else mdFindSeq a b (n + 1) (y :: rest)
  | _ => none

private def mdFlush (acc : List (String × MdKind)) (buf : List Char) (k : MdKind) :
    List (String × MdKind) :=
  if buf.isEmpty then acc else acc ++ [(String.ofList buf.reverse, k)]

/-- Scanner for `mdSpans`: `buf` holds the pending plain-text characters in reverse. -/
private partial def mdScan (acc : List (String × MdKind)) (buf : List Char) :
    List Char → List (String × MdKind)
  | [] => mdFlush acc buf .plain
  | c :: rest =>
    if c == '`' then
      match mdFindFrom '`' 0 rest with
      | some i =>
        let span := mdFlush (mdFlush acc buf .plain) (rest.take i).reverse .code
        mdScan span [] (rest.drop (i + 1))
      | none => mdScan acc ('`' :: buf) rest
    else if c == '*' && rest.head? == some '*' then
      match mdFindSeq '*' '*' 0 (rest.drop 1) with
      | some i =>
        let span := mdFlush (mdFlush acc buf .plain) ((rest.drop 1).take i).reverse .bold
        mdScan span [] (rest.drop (i + 3))
      | none => mdScan acc ('*' :: buf) rest
    else if c == '*' then
      match mdFindFrom '*' 0 rest with
      | some i =>
        let span := mdFlush (mdFlush acc buf .plain) (rest.take i).reverse .italic
        mdScan span [] (rest.drop (i + 1))
      | none => mdScan acc ('*' :: buf) rest
    else if c == '[' then
      match mdFindSeq ']' '(' 0 rest with
      | some j =>
        let after := rest.drop (j + 2)
        match mdFindFrom ')' 0 after with
        | some k =>
          let url := String.ofList (after.take k)
          let span := mdFlush (mdFlush acc buf .plain) (rest.take j).reverse .link
          let span := mdFlush span ((" (" ++ url ++ ")").toList.reverse) .plain
          mdScan span [] (after.drop (k + 1))
        | none => mdScan acc ('[' :: buf) rest
      | none => mdScan acc ('[' :: buf) rest
    else mdScan acc (c :: buf) rest

/-- Split one line into markdown-lite spans: `**bold**`, `*italic*`, `` `code` `` and
`[text](url)` links (the url keeps rendering in parentheses). Unterminated markers stay
literal. -/
private def mdSpans (line : String) : List (String × MdKind) :=
  mdScan [] [] line.toList

/-- Opening and closing a Mermaid block require separate lines. Avoid
splitting and trimming an entire single-line response as each token arrives. -/
def hasMermaidFence (s : String) : Bool :=
  s.contains '\n' && (splitMermaidFences s).any (·.1)

/-- True when a single line needs the markdown-lite pipeline: a heading or bullet
prefix, or any inline marker character (`*`, backtick, `[`). Plain lines keep the
pre-shaped fast path so stream frames paint their already-shaped runs as-is. -/
def needsMarkdownLite (line : String) : Bool :=
  if line.any (fun c => c == '*' || c == '`' || c == '[') then true
  else
    let space := fun c : Char => c == ' ' || c == '\t'
    let l := (line.dropWhile space).dropEndWhile space
    if l.startsWith '-' then l.startsWith "- "
    else if l.startsWith '#' then
      let rest := l.dropWhile (· == '#')
      -- Each '#' is one byte. A space after trimming has content after it.
      l.utf8ByteSize - rest.utf8ByteSize <= 6 && rest.startsWith ' '
    else false

/-- One markdown-lite line of the live transcript, synthesized from plain text; the runtime
`shapeWidgetTree` pass re-shapes synth runs with HarfBuzz on real displays. -/
def liveProseLine (theme : Theme) (colW width : SubPx) (line0 : String) :
    Option WidgetNode :=
  let line := mermaidTrim line0
  let hashes := (line.toList.takeWhile (· == '#')).length
  let rest := line.toList.drop hashes
  if line.isEmpty then none
  else if hashes >= 1 && hashes <= 6 && rest.length > 1 && rest.head? == some ' ' then
    let heading := mermaidTrim (String.ofList (rest.drop 1))
    let hSize := if hashes <= 1 then theme.typo.xl else if hashes == 2 then theme.typo.lg else theme.typo.md
    let lh := if hashes <= 2 then theme.typo.lineHeading else theme.typo.lineRelaxed
    let hStyle : TextStyle := { Theme.headingText theme with sizeSub := hSize, lineHeightSub := lh, weight := 700 }
    let runs := [synthInlineRun { hStyle with color := theme.palette.textPrimary } heading]
    let (_, _, height) := wrapInlineRuns width lh runs
    some (WidgetNode.box
      (BoxStyle.row 0
        |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 4))
        |>.withFixedSize colW (height + pxToSub 8))
      [WidgetNode.text
        (BoxStyle.row 0 |>.withFixedSize width height)
        lh runs])
  else
    let listed := line.startsWith "- " || line.startsWith "* "
    let body := if listed then "• " ++ line.drop 2 else line
    let runs := (mdSpans body).filterMap fun (txt, k) =>
      if txt.isEmpty then none else some (synthInlineRun (mdKindStyle theme k) txt)
    let (_, _, height) := wrapInlineRuns width theme.typo.lineBase runs
    some (WidgetNode.box
      (BoxStyle.row 0
        |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 6))
        |>.withFixedSize colW (height + pxToSub 12))
      [WidgetNode.text
        (BoxStyle.row 0 |>.withFixedSize width height)
        theme.typo.lineBase runs])

/-- One monospace code row of a non-mermaid fence; blank fence lines become thin spacers. -/
def liveCodeRow (theme : Theme) (colW width : SubPx) (line : String) : WidgetNode :=
  let runs := if line.isEmpty then []
    else [synthInlineRun { (Theme.codeText theme) with color := theme.palette.textPrimary } line]
  let (_, _, height) := wrapInlineRuns width theme.typo.lineBase runs
  WidgetNode.box
    (BoxStyle.row 0
      |>.withPadding (Edges.xy (pxToSub 20) (pxToSub 2))
      |>.withFixedSize colW (height + pxToSub 4))
    [WidgetNode.text
      (BoxStyle.row 0 |>.withFixedSize width height)
      theme.typo.lineBase runs]

/-- Render prose text line by line in linear time. -/
def liveProseLines (theme : Theme) (colW width : SubPx) (text : String) : List WidgetNode :=
  Id.run do
    let mut rows : Array WidgetNode := #[]
    let mut inFence := false
    for line in text.splitOn "\n" do
      let t := mermaidTrim line
      if t.startsWith "```" then
        inFence := !inFence
      else if inFence then
        rows := rows.push (liveCodeRow theme colW width line)
      else
        match liveProseLine theme colW width line with
        | some row => rows := rows.push row
        | none => pure ()
    return rows.toList

/-- Render one turn's text: mermaid fences become diagram widgets; everything else becomes
markdown-lite prose rows. -/
def buildOneLiveTurn (theme : Theme) (colW width : SubPx) (base : Nat) (text : String) :
    List WidgetNode × Nat := Id.run do
  let mut rows : Array WidgetNode := #[]
  let mut next := base
  for (isFence, seg) in splitMermaidFences text do
    if isFence then
      match parseMermaidFlowchart seg with
      | some spec0 =>
        let spec := { spec0 with nodes := spec0.nodes.mapIdx fun i n =>
          { n with widgetId := some (next + i) } }
        rows := rows.push (buildMermaidDiagramWidget theme colW spec)
        next := next + liveDiagramStride
      | none =>
        for r in liveProseLines theme colW width seg do
          rows := rows.push r
    else
      for r in liveProseLines theme colW width seg do
        rows := rows.push r
  return (rows.toList, next)

/-- Render the completed live turns oldest first in O(N) time. -/
def buildLiveTurnsNodes (theme : Theme) (colW width : SubPx) (turns : List String) :
    List WidgetNode × Nat := Id.run do
  let mut rows : Array WidgetNode := #[]
  let mut base := liveDiagramBandBase
  for turn in turns do
    let (rs, b) := buildOneLiveTurn theme colW width base turn
    for r in rs do
      rows := rows.push r
    base := b
  return (rows.toList, base)

/-- Resolve the exact logical `(availW, availH)` in `SubPx` used by `buildDesktopScreen`.
When `logicalSubSize?` is supplied (the window's `Wayland.logicalSubSize`), it avoids
fractional-HiDPI rounding drift from ceiling-rounded device `viewport`. -/
def resolvedLogicalSubSize (scale120 : Nat) (viewport : Rect)
    (logicalSubSize? : Option (SubPx × SubPx) := none) : SubPx × SubPx :=
  match logicalSubSize? with
  | some sz => sz
  | none =>
    let s := max 1 scale120
    ((viewport.w.toNat * subPerPx * scaleDen) / s,
     (viewport.h.toNat * subPerPx * scaleDen) / s)

/-- Compute the transcript pane logical width in `SubPx`, matching `Screens.buildDesktopScreen`. -/
@[inline] def DesktopState.transcriptPaneWidth (st : DesktopState) (availW : SubPx) : SubPx :=
  let mainW : SubPx := availW - st.sidebarWidth
  if st.screen == .missionSplitDiff then pxToSub 688 - st.theme.borderWidth
  else if st.screen == .missionTranscript && st.sidePanelOpen then
    mainW - min (pxToSub 480) (mainW / 2) - st.theme.borderWidth
  else mainW

/-- Measure the current rendered transcript `(contentH, bodyH)` in `SubPx`, matching
`buildMissionTranscriptBody` so scroll-anchor updates clamp against the actual layout. -/
def measureTranscriptContentHeight (st : DesktopState) (scale120 : Nat) (viewport : Rect)
    (logicalSubSize? : Option (SubPx × SubPx) := none) : SubPx × SubPx := Id.run do
  let (availW, availH) := resolvedLogicalSubSize scale120 viewport logicalSubSize?
  let transcriptW : SubPx := st.transcriptPaneWidth availW
  let colW : SubPx := min (pxToSub 748) (transcriptW - pxToSub 48)
  let width : SubPx := transcriptTextWidth transcriptW
  let bodyH : SubPx := availH - chromeHeaderHeightSub - chromeComposerHeightSub
  let (priorRows, nextBand) := buildLiveTurnsNodes st.theme colW width st.liveTurns
  let currentText := streamedText st
  let streamRows :=
    if currentText.isEmpty then [] else (buildOneLiveTurn st.theme colW width nextBand currentText).1
  let mut totalH : SubPx := 0
  let mut rowCount : Nat := 0
  if st.showsHistoryBanner then
    totalH := totalH + transcriptHistoryBannerHeightSub
    rowCount := rowCount + 1
  for row in priorRows do
    let (_, rowH) := measureNode colW row.toLayoutNode
    totalH := totalH + rowH
    rowCount := rowCount + 1
  for row in streamRows do
    let (_, rowH) := measureNode colW row.toLayoutNode
    totalH := totalH + rowH
    rowCount := rowCount + 1
  if st.selectedCard.isSome then
    totalH := totalH + pxToSub 21
    rowCount := rowCount + 1
  let gaps : SubPx := if rowCount > 1 then (rowCount - 1) * transcriptColumnGapSub else 0
  return (pxToSub 3 + totalH + gaps, bodyH)

/-- Exact signed `SubPx` height change above the first previously-loaded turn when
`addedTurns` are prepended and the top history banner toggles `hadBanner → willHaveBanner`. -/
def measurePrependedHeightDelta (st : DesktopState) (scale120 : Nat) (viewport : Rect)
    (addedTurns : List String) (hadBanner willHaveBanner : Bool)
    (logicalSubSize? : Option (SubPx × SubPx) := none) : Int := Id.run do
  let (availW, _) := resolvedLogicalSubSize scale120 viewport logicalSubSize?
  let transcriptW : SubPx := st.transcriptPaneWidth availW
  let colW : SubPx := min (pxToSub 748) (transcriptW - pxToSub 48)
  let width : SubPx := transcriptTextWidth transcriptW
  let (addedRows, _) := buildLiveTurnsNodes st.theme colW width addedTurns
  let mut delta : Int := 0
  for row in addedRows do
    let (_, rowH) := measureNode colW row.toLayoutNode
    delta := delta + (rowH : Int) + (transcriptColumnGapSub : Int)
  let bannerStep : Int := (transcriptHistoryBannerHeightSub : Int) + (transcriptColumnGapSub : Int)
  if !hadBanner && willHaveBanner then
    delta := delta + bannerStep
  else if hadBanner && !willHaveBanner then
    delta := delta - bannerStep
  return delta

private def eraseFirstText (target : String) : List String → Bool × List String
  | [] => (false, [])
  | x :: xs =>
    if x == target then (true, xs)
    else
      let (hit, rest) := eraseFirstText target xs
      (hit, x :: rest)

/-- Access loss (Core unreachable or an invalid projection) is not a turn boundary: the
shown content came from a stream the client can no longer read, so clear the earlier
and current output instead of archiving it, and drop the retained reply so later
roster frames cannot resurrect it. A fresh bubble read repopulates. Revocation is
already distinct: it closes the subscription and leaves the mission. -/
def clearLiveTranscript (st : DesktopState) : DesktopState :=
  { st with
    liveTurns := []
    liveTurnIds := []
    unmatchedCanonicalTexts := []
    livePersistedCount := 0
    historyHasMore := false
    historyNextCursor := none
    historyLoading := false
    historyLoadError := false
    scroll := {}
    stream := { st.stream with shown := [], pending := [] } }

/-- Cold open or recovery of a persisted mission: returns `(nextState, damage, replaced)`
where `replaced = true` only when the full persisted window and paging cursor were replaced
(never on a tail-only recovery merge, which preserves already-paged older turns, cursor state,
and any in-flight `historyLoading` request). -/
def applyHistoryBatchEx (scale : Nat) (viewport : Rect) (st : DesktopState) (mission : String)
    (batch : HistoryBatch) : DesktopState × Damage × Bool := Id.run do
  if !st.liveData || st.screen != .missionTranscript || st.openMission != some mission then
    return (st, none, false)
  let kindsArr := batch.turnKinds.toArray
  let mut seen : Std.HashSet String := {}
  let mut entries : Array (String × String × HistoryTurnKind) := #[]
  let mut texts : Array String := #[]
  let mut ids : Array String := #[]
  let mut unmatchedCanon : Array String := #[]
  let mut rawIdx : Nat := 0
  for (tid, txt) in batch.turns do
    let kind := kindsArr[rawIdx]?.getD .other
    rawIdx := rawIdx + 1
    if txt.isEmpty then continue
    if !tid.isEmpty then
      if seen.contains tid then continue
      seen := seen.insert tid
      ids := ids.push tid
    entries := entries.push (tid, txt, kind)
    texts := texts.push txt
    if kind == .unmatchedCanonical then
      unmatchedCanon := unmatchedCanon.push txt
  let hasMore := batch.hasMore && batch.nextCursor.isSome
  let nextCursor := if hasMore then batch.nextCursor else none
  if texts.isEmpty && !hasMore then
    return (st, none, false)
  -- Recovery merge path: if persisted turns are already loaded and overlap the
  -- incoming `/open` tail, keep all already-paged older turns, cursor state,
  -- and any in-flight older-page fetch.
  if !st.liveTurnIds.isEmpty then
    let existingIds : Std.HashSet String := Std.HashSet.ofList st.liveTurnIds
    let mut lastOverlap : Option Nat := none
    for i in [:entries.size] do
      let (tid, _, _) := entries[i]!
      if !tid.isEmpty && existingIds.contains tid then
        lastOverlap := some i
    if let some idx := lastOverlap then
      let mut addedTexts : Array String := #[]
      let mut addedIds : Array String := #[]
      let mut addedCanon : Array String := #[]
      for i in [idx + 1 : entries.size] do
        let (tid, txt, kind) := entries[i]!
        if !tid.isEmpty && existingIds.contains tid then continue
        if !tid.isEmpty then addedIds := addedIds.push tid
        addedTexts := addedTexts.push txt
        if kind == .unmatchedCanonical then
          addedCanon := addedCanon.push txt
      let prefixLen := min st.livePersistedCount st.liveTurns.length
      let mergedTurns := st.liveTurns.take prefixLen ++ addedTexts.toList
      let mergedIds := st.liveTurnIds ++ addedIds.toList
      let mergedCanon := st.unmatchedCanonicalTexts ++ addedCanon.toList
      let mergedCount := mergedTurns.length
      let turnsAdvanced := mergedTurns != st.liveTurns || mergedIds != st.liveTurnIds ||
        mergedCount != st.livePersistedCount || mergedCanon != st.unmatchedCanonicalTexts
      if !turnsAdvanced then
        return (st, none, false)
      -- When persisted history advances past the previously-streamed turn (e.g. after
      -- a live Send or degraded recovery), clear `stream` so the accompanying empty `B`
      -- turn-boundary frame does not archive the already-persisted turn a second time.
      return ({ st with
        liveTurns := mergedTurns
        liveTurnIds := mergedIds
        unmatchedCanonicalTexts := mergedCanon
        livePersistedCount := mergedCount
        stream := { st.stream with shown := [], pending := [] } },
        some (transcriptDamageRect scale viewport st.sidebarWidth), false)
  let textList := texts.toList
  let idList := ids.toList
  let canonList := unmatchedCanon.toList
  if st.liveTurns == textList && st.liveTurnIds == idList &&
      st.unmatchedCanonicalTexts == canonList &&
      (st.liveTurnIds.isEmpty || st.livePersistedCount == textList.length) &&
      st.historyHasMore == hasMore && st.historyNextCursor == nextCursor &&
      !st.historyLoading && !st.historyLoadError then
    return (st, none, false)
  return ({ st with
    liveTurns := textList
    liveTurnIds := idList
    unmatchedCanonicalTexts := canonList
    livePersistedCount := textList.length
    historyHasMore := hasMore
    historyNextCursor := nextCursor
    historyLoading := false
    historyLoadError := false
    stream := { st.stream with shown := [], pending := [] } },
    some (transcriptDamageRect scale viewport st.sidebarWidth), true)

/-- Cold open or recovery of a persisted mission: the Core `/open` window owns the
initial completed turns and continuation cursor; the live bubble keeps owning the
current turn. Empty, foreign or identical batches are no-ops. -/
def applyHistoryBatch (scale : Nat) (viewport : Rect) (st : DesktopState) (mission : String)
    (batch : HistoryBatch) : DesktopState × Damage :=
  let (st', dmg, _) := applyHistoryBatchEx scale viewport st mission batch
  (st', dmg)

/-- Compatibility wrapper for callers passing plain turn strings without paging metadata. -/
def applyHistoryTurns (scale : Nat) (viewport : Rect) (st : DesktopState) (mission : String)
    (turns : List String) : DesktopState × Damage :=
  applyHistoryBatch scale viewport st mission { turns := turns.map (fun t => ("", t)) }

/-- Prepend an on-demand older history page while deduplicating by event/row ID and
cross-page `assistant_message` / `assistant_message_canonical` claims, verifying the
originating cursor still matches `st.historyNextCursor` (when supplied), and preserving
the reader's scroll anchor so the currently visible turn does not jump. -/
def applyOlderHistoryBatch (scale : Nat) (viewport : Rect) (st : DesktopState) (mission : String)
    (batch : HistoryBatch) (requestedCursor : Option Int := none)
    (logicalSubSize? : Option (SubPx × SubPx) := none) : DesktopState × Damage := Id.run do
  if !st.liveData || st.screen != .missionTranscript || st.openMission != some mission then
    return (st, none)
  if let some req := requestedCursor then
    if !st.historyHasMore || st.historyNextCursor != some req then
      return (st, none)
  let kindsArr := batch.turnKinds.toArray
  let mut seen : Std.HashSet String := Std.HashSet.ofList st.liveTurnIds
  let mut uniqueEntries : Array (String × String × HistoryTurnKind) := #[]
  let mut rawIdx : Nat := 0
  for (tid, txt) in batch.turns do
    let kind := kindsArr[rawIdx]?.getD .other
    rawIdx := rawIdx + 1
    if txt.isEmpty then continue
    if !tid.isEmpty then
      if seen.contains tid then continue
      seen := seen.insert tid
    uniqueEntries := uniqueEntries.push (tid, txt, kind)
  -- Scan newest-to-oldest so any already-loaded unmatched `assistant_message_canonical`
  -- claims its matching earlier plain `assistant_message` across the page boundary.
  let mut remainingCanon : List String := st.unmatchedCanonicalTexts
  let mut revTexts : Array String := #[]
  let mut revIds : Array String := #[]
  let mut revNewCanon : Array String := #[]
  for revIdx in [:uniqueEntries.size] do
    let i := uniqueEntries.size - 1 - revIdx
    let (tid, txt, kind) := uniqueEntries[i]!
    if !tid.isEmpty then revIds := revIds.push tid
    if kind == .plainAssistant then
      let (claimed, nextCanon) := eraseFirstText txt remainingCanon
      if claimed then
        remainingCanon := nextCanon
        continue
    revTexts := revTexts.push txt
    if kind == .unmatchedCanonical then
      revNewCanon := revNewCanon.push txt
  let addedList := revTexts.reverse.toList
  let addedIdsList := revIds.reverse.toList
  let nextCanonList := revNewCanon.reverse.toList ++ remainingCanon
  let hadBanner := st.showsHistoryBanner
  let hasMore := batch.hasMore && batch.nextCursor.isSome
  let nextCursor := if hasMore then batch.nextCursor else none
  let willHaveBanner := st.liveData && hasMore
  let (oldContentH, bodyH) := measureTranscriptContentHeight st scale viewport logicalSubSize?
  let delta := measurePrependedHeightDelta st scale viewport addedList hadBanner willHaveBanner logicalSubSize?
  let newContentH : SubPx := (max 0 ((oldContentH : Int) + delta)).toNat
  let newLimit := scrollLimit newContentH bodyH
  let scroll' :=
    if st.scroll.pinned && oldContentH > bodyH then st.scroll
    else
      let oldOffset := (st.scroll.onLayout oldContentH bodyH).topSub
      let adjusted : SubPx := (max 0 ((oldOffset : Int) + delta)).toNat
      { pinned := false, topSub := min newLimit adjusted }
  return ({ st with
    liveTurns := addedList ++ st.liveTurns
    liveTurnIds := addedIdsList ++ st.liveTurnIds
    unmatchedCanonicalTexts := nextCanonList
    livePersistedCount := st.livePersistedCount + addedList.length
    historyHasMore := hasMore
    historyNextCursor := nextCursor
    historyLoading := false
    historyLoadError := false
    scroll := scroll' },
    some (transcriptDamageRect scale viewport st.sidebarWidth))

end OrbDesktop
