/-
  OrbCore.GoogleAiPlanAccounts: Google AI Ultra plan sign-ins kept per Antigravity account, and lent
  to one OpenCode or Pi turn at a time. Spec: `docs/harnesses/google-ai-plan.md`.

  - A sign-in is the harness's own (`OrbBin.GoogleAiPlan.signInArgs?`), run on Core under a pty in a
    private directory: Core returns Google's link, the user signs in in their browser and pastes the
    address it ends on, Core types it into the harness and keeps what the harness wrote, sealed in
    Core's encrypted store (`Managed.sealPlanLogin`). Orb has no OAuth code or client id of its own.
  - Up to two sign-ins per account: OpenCode's and Pi's (each harness has its own Google client).
  - This module owns their state (`google-ai-plan-accounts.json`: statuses and leases, no secret):
    a turn borrows a sign-in under a lease (`lend`), writes back what the harness refreshed
    (`storeBack`), and its end says what it means for the plan (`finish`,
    `OrbBin.GoogleAiPlan.classify?`): monthly allowance used parks the sign-in until the reset,
    sign in again and not eligible stop it until a reconnect or a manual clear, success clears.
  - Nothing here touches Antigravity's own quota pools: the plan is a separate allowance.
-/
import OrbCore.ProcessState
import Std.Sync.Mutex
import LeanSys.Auth
import Orb.LaunchAdmission
import OrbBin.Json
import OrbBin.PosixExt
import OrbBin.GoogleAiPlan
import OrbBin.ClaudeControl
import OrbCore.Managed

namespace OrbCore.GoogleAiPlanAccounts

open OrbBin.Json

/-- One sign-in Core keeps: its account, harness and what the last turn said about it. -/
structure Login where
  account : String
  harness : String
  connectedAt : Nat := 0
  /-- `OrbBin.GoogleAiPlan.Status.key`. -/
  status : String := "ok"
  detail : String := ""
  statusAt : Nat := 0
  /-- Monthly allowance used: not chosen before this time. -/
  parkedUntil : Nat := 0
  meterAt : Nat := 0
  resetAt : Nat := 0
  usedTenths : Nat := 0
  deriving Repr, Inhabited, BEq

/-- A sign-in lent to one turn of `mission`. Only the hash of the turn's write-back token is kept. -/
structure Lease where
  mission : String
  account : String
  harness : String
  /-- Remote job UUID or host run ID. An absent key never matches a remote
      outcome, including on upgrade from a lease without job identity. -/
  jobId : String := ""
  tokenSha : String
  startedAt : Nat
  expires : Nat
  /-- Retain enough information to clean up a running host turn, without
      blocking or changing a replacement sign-in, even within one second. -/
  retired : Bool := false
  /-- A sibling refreshed the shared login. Still owns cleanup and quota reporting. -/
  stale : Bool := false
  /-- A turn on Core's host: the private directory holding the lent sign-in, and the binary that
      reads it back. Empty for a turn elsewhere, which writes back itself. -/
  dir : String := ""
  bin : String := ""
  deriving Repr, Inhabited, BEq

structure State where
  logins : Array Login := #[]
  leases : Array Lease := #[]
  deriving Repr, Inhabited

def Login.toJson (l : Login) : JVal := .obj #[
  ("account", .str l.account), ("harness", .str l.harness), ("connected_at", JVal.nat l.connectedAt),
  ("status", .str l.status), ("detail", .str l.detail), ("status_at", JVal.nat l.statusAt),
  ("meter_at", JVal.nat l.meterAt),
  ("reset_at", JVal.nat l.resetAt), ("used_tenths", JVal.nat l.usedTenths),
  ("parked_until", JVal.nat l.parkedUntil)]

def Login.ofJson? (v : JVal) : Option Login := do
  let account ← v.fieldStr? "account"
  let harness ← v.fieldStr? "harness"
  return { account, harness, connectedAt := (v.fieldNat? "connected_at").getD 0
           meterAt := (v.fieldNat? "meter_at").getD 0
           resetAt := (v.fieldNat? "reset_at").getD 0, usedTenths := (v.fieldNat? "used_tenths").getD 0
           status := (v.fieldStr? "status").getD "ok", detail := (v.fieldStr? "detail").getD ""
           statusAt := (v.fieldNat? "status_at").getD 0, parkedUntil := (v.fieldNat? "parked_until").getD 0 }

def Lease.toJson (l : Lease) : JVal := .obj #[
  ("mission", .str l.mission), ("account", .str l.account), ("harness", .str l.harness),
  ("token_sha256", .str l.tokenSha), ("started_at", JVal.nat l.startedAt), ("expires", JVal.nat l.expires),
  ("dir", .str l.dir), ("bin", .str l.bin), ("stale", .bool l.stale), ("retired", .bool l.retired), ("job_id", .str l.jobId)]

def Lease.ofJson? (v : JVal) : Option Lease := do
  let mission ← v.fieldStr? "mission"
  let account ← v.fieldStr? "account"
  let harness ← v.fieldStr? "harness"
  let tokenSha ← v.fieldStr? "token_sha256"
  return { mission, account, harness, tokenSha, jobId := (v.fieldStr? "job_id").getD ""
           startedAt := (v.fieldNat? "started_at").getD 0
           expires := (v.fieldNat? "expires").getD 0, dir := (v.fieldStr? "dir").getD ""
           stale := (v.fieldBool? "stale").getD false
           bin := (v.fieldStr? "bin").getD "", retired := (v.fieldBool? "retired").getD false }

def State.toJson (st : State) : JVal :=
  .obj #[("logins", .arr (st.logins.map Login.toJson)), ("leases", .arr (st.leases.map Lease.toJson))]

def State.ofJson (v : JVal) : State :=
  { logins := ((v.fieldArr? "logins").getD #[]).filterMap Login.ofJson?
    leases := ((v.fieldArr? "leases").getD #[]).filterMap Lease.ofJson? }

def statePath (root : String) : System.FilePath :=
  System.FilePath.mk root / "google-ai-plan-accounts.json"

def load (root : String) : IO State := do
  let raw ← try IO.FS.readFile (statePath root) catch _ => return {}
  match parse raw with
  | .ok v => return State.ofJson v
  | .error _ => return {}

private def save (root : String) (st : State) : IO Unit := do
  discard <| OrbBin.PosixExt.writeAtomicPrivate0600 (statePath root) ((renderCompact st.toJson ++ "\n").toUTF8)

/-- Read, change and write the state under the one lock (this module is its only writer). -/
def update {α : Type} (root : String) (f : State → State × α) : IO α :=
  stateLock.atomically do
    let (next, a) := f (← load root)
    save root next
    return a

private def sha (s : String) : String :=
  LeanSys.Auth.bytesToHexLower (LeanSys.Auth.sha256Bytes s.toUTF8)

/-- Name of an account's sign-in for `harness` in the sealed store. -/
def slotOf (account harness : String) : String :=
  harness ++ "-" ++ sha account

/-! ## What the state says -/

def findLogin? (st : State) (account harness : String) : Option Login :=
  st.logins.find? fun l => l.account == account && l.harness == harness

def hasLogin (st : State) (account harness : String) : Bool :=
  (findLogin? st account harness).isSome

def leased (st : State) (account harness : String) (now : Nat) : Bool :=
  st.leases.any fun l => !l.retired && l.account == account && l.harness == harness && l.expires > now

/-- A status that keeps the sign-in out of turns until the user acts (or the pilot is over). -/
def blocking (status : String) : Bool :=
  status == "reconnect" || status == "not_eligible" || status == "ended"

private def hasMonthlyReset (l : Login) : Bool :=
  (l.parkedUntil > 0 && l.resetAt == l.parkedUntil) || OrbBin.GoogleAiPlan.resetSecs l.detail 0 > 0

/-- Google charges all connected apps against one account allowance. Read legacy
    per-login refusals too, including a refusal recorded before this upgrade. -/
def monthlyPark? (st : State) (account : String) (now : Nat) : Option Login :=
  st.logins.foldl (fun (best : Option Login) l =>
    if l.account == account && l.status == "monthly_used" && l.parkedUntil > now &&
        best.all (fun b => b.parkedUntil < l.parkedUntil) then some l else best) (none : Option Login)

/-- The sign-in can run a turn now: it exists, nothing blocks it, its monthly allowance is not
    parked and any existing leases permit another mission. -/
def usable (st : State) (account harness : String) (now : Nat) : Bool :=
  match findLogin? st account harness with
  | none => false
  | some l => now < OrbBin.GoogleAiPlan.pilotEndEpoch && !blocking l.status &&
      (monthlyPark? st account now).isNone && (!leased st account harness now || harness == "opencode")

/-- A sign-in after a turn whose end said `outcome` (`OrbBin.GoogleAiPlan.classify?`). -/
def applyOutcome (l : Login) (now : Nat) : OrbBin.GoogleAiPlan.Status × String → Login
  | (.ok, _) => { l with status := "ok", detail := "", statusAt := now, parkedUntil := 0 }
  | (.monthly, hint) =>
    { l with status := "monthly_used", detail := hint, statusAt := now,
             parkedUntil := now + OrbBin.GoogleAiPlan.resetSecs hint }
  | (s, d) => { l with status := s.key, detail := d, statusAt := now, parkedUntil := 0 }

/-- The status shown for a sign-in: the pilot's end wins, and a monthly park that has run out
    reads as available again. -/
def shownStatus (l : Login) (now : Nat) : String :=
  if now ≥ OrbBin.GoogleAiPlan.pilotEndEpoch then "ended"
  else if l.status == "monthly_used" && l.parkedUntil ≤ now then "ok"
  else l.status

/-- An account's sign-ins as the Inference page shows them (never a credential). -/
def rows (st : State) (account : String) (now : Nat) : Array JVal :=
  (st.logins.filter (·.account == account)).map fun l =>
    let shown := shownStatus l now
    JVal.obj #[("harness", .str l.harness), ("status", .str shown),
      ("detail", .str (if shown == l.status then l.detail else "")),
      ("status_at", JVal.nat l.statusAt), ("connected_at", JVal.nat l.connectedAt),
      ("parked_until", JVal.nat (if shown == "monthly_used" then l.parkedUntil else 0)),
      ("available", .bool (usable st l.account l.harness now)),
      ("in_use", .bool (leased st l.account l.harness now))]

/-- Whether turns that may borrow from `accounts` can run the plan models of `harness`: one of
    them has a sign-in for it that Google has not refused, before the pilot's end. The pickers list
    the models then (`/api/providers/backend-models`). -/
def offers (st : State) (accounts : Array String) (harness : String) (now : Nat) : Bool :=
  now < OrbBin.GoogleAiPlan.pilotEndEpoch && accounts.any fun id =>
    (findLogin? st id harness).any fun l => l.status != "not_eligible" && l.status != "ended"

/-- Use only the active plan entry in the harness export. Never refresh or log it. -/
private def meterAccess? (raw harness : String) (now : Nat) : Option String := do
  let .ok doc := parse raw | none
  let entry ← if harness == "pi" then some doc else do
    let .arr entries := doc | none
    let #[active] := entries.filter (fun e => e.fieldStr? "integrationID" == some "google-ai-plan" &&
      e.fieldBool? "active" == some true) | none
    active.field? "value"
  guard (entry.fieldStr? "type" == some "oauth")
  guard ((← entry.fieldNat? "expires") > now * 1000)
  let access ← entry.fieldStr? "access"
  guard (!access.isEmpty && access.toList.all (fun c => c.toNat > 32 && c.toNat < 127))
  return access

/-- The usage upkeep loop probes each account once per pass. Network I/O
    never holds the state lock. Drop replies after any account state change. -/
def refreshMeter (root account : String) (now : Nat)
    (fetch : String → IO (Option (Nat × Nat))) : IO Unit := do
  let snapshot := (← load root).logins.filter fun l => l.account == account
  for l in snapshot do
    if blocking l.status then continue
    let .ok raw ← OrbCore.Managed.openPlanLogin root (slotOf account l.harness) | continue
    let some access := meterAccess? raw l.harness now | continue
    let some (used, reset) ← fetch access | continue
    if reset != 0 && reset ≤ now then continue
    update root fun st =>
      if (st.logins.filter fun x => x.account == account) != snapshot then (st, ()) else
      let measured : Login := { l with meterAt := now, usedTenths := used, resetAt := reset }
      let next := if used < 1000 then measured else
        if reset > now then { measured with status := "monthly_used", parkedUntil := reset, statusAt := now, detail := "" }
        else if (monthlyPark? st account now).isSome then measured else applyOutcome measured now (.monthly, "")
      let logins := st.logins.map fun x =>
        if x == l then next
        else if x.account == account && x.status == "monthly_used" && used == 1000 && reset > now then
          { x with parkedUntil := reset, resetAt := reset }
        else x
      ({ st with logins }, ())
    return

/-- `GET /api/google-ai-plan`: the sign-ins of every Antigravity account the caller sees
    (`(id, manages)`). -/
def overview (st : State) (accounts : Array (String × Bool)) (now : Nat) : JVal :=
  .obj #[
    ("pilot_end", JVal.nat OrbBin.GoogleAiPlan.pilotEndEpoch),
    ("ended", .bool (now ≥ OrbBin.GoogleAiPlan.pilotEndEpoch)),
    ("accounts", .arr (accounts.map fun (id, mine) =>
      let park := monthlyPark? st id now
      let meter := st.logins.foldl (fun (best : Option Login) l =>
        if l.account == id && l.meterAt > 0 && l.meterAt + 600 > now &&
           (l.resetAt == 0 || l.resetAt > now) && best.all (fun b => b.meterAt < l.meterAt)
        then some l else best) none
      let reset := (meter.map (·.resetAt)).getD 0
      let percent : JVal := match meter with
        | some l => if l.usedTenths < 1000 then .num s!"{l.usedTenths / 10}.{l.usedTenths % 10}" else .null
        | none => .null
      .obj #[("account_id", .str id), ("manage", .bool mine),
        ("monthly_exhausted", .bool park.isSome),
        ("monthly_used_percent", if park.isSome then JVal.nat 100 else percent),
        ("monthly_until", JVal.nat ((park.map (·.parkedUntil)).getD reset)),
        ("monthly_reset_known", .bool (match park with
          | some l => hasMonthlyReset l
          | none => reset > now)),
        ("logins", .arr (rows st id now))]))]

/-- Why no sign-in among `candidates` can run a turn of `harness` now. -/
def unavailableReason (st : State) (candidates : Array String) (harness : String) (now : Nat) : String :=
  let name := OrbBin.GoogleAiPlan.harnessName harness
  let ls := candidates.filterMap (findLogin? st · harness)
  let parked := ls.filterMap fun l => monthlyPark? st l.account now
  if now ≥ OrbBin.GoogleAiPlan.pilotEndEpoch then
    "The Google AI Ultra plan pilot has ended."
  else if ls.isEmpty then
    s!"No account has a Google AI Ultra plan sign-in for {name}. Connect one in Inference, on a Google Antigravity account."
  else if harness != "opencode" && ls.any (fun l => leased st l.account harness now && !blocking l.status && (monthlyPark? st l.account now).isNone) then
    s!"Every available Google AI Ultra plan sign-in for {name} is in use by another turn. Try again when it ends."
  else if ls.all (·.status == "not_eligible") then
    s!"None of the connected accounts is eligible for the Google AI Ultra plan in {name}. See Inference."
  else if ls.all (·.status == "ended") then
    s!"The Google AI Ultra plan is currently unavailable for {name}."
  else if !parked.isEmpty && parked.size == ls.size then
    let soonest := (parked.map (·.parkedUntil)).foldl min (parked[0]!.parkedUntil)
    let hours := (soonest - now + 3599) / 3600
    let advice := if parked.any (fun l => l.parkedUntil == soonest && hasMonthlyReset l) then
      "The next one resets in about" else "Retry in about"
    s!"The monthly Google AI Ultra allowance is used on every account signed in for {name}. {advice} {hours} h."
  else if ls.any (·.status == "reconnect") then
    let count := (ls.filter (·.status == "reconnect")).size
    let reason :=
      if count == 1 then "One account needs to sign in again."
      else if count == ls.size then s!"All {count} configured accounts need to sign in again."
      else s!"{count} accounts need to sign in again."
    s!"Google AI Ultra plan unavailable for {name}. {reason} Reconnect in Inference."
  else
    s!"No Google AI Ultra plan sign-in for {name} can run a turn now (not eligible, or monthly allowance used). See Inference."

/-- The account a plan turn of `harness` runs on, among `candidates` (the owner's Antigravity
    accounts, in priority order): the first whose sign-in for the harness is `usable` and whose VPN
    route can be had now (`vpnBlocked`). The rule is `Orb.LaunchAdmission.chooseAccountDetailed`,
    the one every Antigravity turn follows; a waiting route or an unusable sign-in is refused
    rather than run. -/
def choose (st : State) (candidates : Array String) (harness : String) (now : Nat)
    (vpnBlocked : String → IO Bool) : IO (Except String String) := do
  match ← Orb.LaunchAdmission.chooseAccountDetailed candidates (hasLogin st · harness)
      (fun a => pure (usable st a harness now)) vpnBlocked with
  | .ready a => return .ok a
  | .routeWaiting _ =>
    return .error "The VPN route of every account with a usable Google AI Ultra plan sign-in is unavailable right now. Try again in a minute."
  | .noneUsable _ | .noAccount => return .error (unavailableReason st candidates harness now)

/-! ## Keeping sign-ins -/

/-- The prior sign-in and its in-flight results cease to be authoritative
    together. Other harnesses and accounts are unaffected. -/
def retireLogin (st : State) (account harness : String) : State :=
  { logins := st.logins.filter fun l => !(l.account == account && l.harness == harness)
    leases := st.leases.map fun l =>
      if l.account == account && l.harness == harness then { l with retired := true } else l }

def replacement (st : State) (account harness : String) (now : Nat) : State :=
  let prior := retireLogin st account harness
  let fresh : Login := { account, harness, connectedAt := now, statusAt := now }
  let login := match monthlyPark? st account now with
    | some l => if l.harness == harness then { l with connectedAt := now } else fresh
    | none => fresh
  { prior with logins := #[login] ++ prior.logins }

def connect (root account harness login : String) (now : Nat) : IO (Except String Unit) :=
  stateLock.atomically do
    let st ← load root
    if let .error e ← OrbCore.Managed.sealPlanLogin root (slotOf account harness) login then return .error e
    save root (replacement st account harness now)
    return .ok ()

def disconnect (root account harness : String) : IO Unit :=
  stateLock.atomically do
    let st ← load root
    let prior := retireLogin st account harness
    let logins := prior.logins.map fun l =>
      match monthlyPark? st account 0 with
      | some p => if l.account == account && !blocking l.status && p.parkedUntil > l.parkedUntil then
          { l with status := p.status, statusAt := p.statusAt, detail := p.detail,
                   parkedUntil := p.parkedUntil, resetAt := p.resetAt }
        else l
      | none => l
    save root { prior with logins }
    OrbCore.Managed.deletePlanLogin root (slotOf account harness)

/-- Forget what turns said about a sign-in (the user's Clear). -/
def clearStatus (root account harness : String) (now : Nat) : IO Unit :=
  update root fun st => ({ st with logins := st.logins.map fun l =>
    if l.account == account && l.harness == harness then applyOutcome l now (.ok, "") else l }, ())

/-! ## Lending a sign-in to a turn -/

private def newToken : IO String := do
  return "orb-plan-v1_" ++ (← OrbBin.PosixExt.newUuidV4) ++ (← OrbBin.PosixExt.newUuidV4)

def release (root mission token : String) : IO Unit :=
  let expected := sha token
  update root fun st =>
    ({ st with leases := st.leases.filter (fun l => !l.dir.isEmpty || l.mission != mission || l.tokenSha != expected) }, ())

private def safeSegment (s : String) : String :=
  String.ofList (s.toList.filter fun c => c.isAlphanum || c == '-' || c == '_')

/-- Only the generated host directory belongs to a grant. Pi also stores sessions there.
    Called under stateLock so an expired callback cannot clean a successor's files. -/
private def cleanHostFiles (root : String) (l : Lease) : IO Unit := do
  let safe := safeSegment l.mission
  unless !safe.isEmpty && (l.harness == "pi" || l.harness == "opencode") &&
      l.dir == s!"{root}/core-turns/google-ai-plan/{l.harness}/{safe}" do
    throw (IO.userError "google_ai_plan_invalid_directory")
  try
    if l.harness == "pi" then IO.FS.removeFile (System.FilePath.mk l.dir / "auth.json")
    else IO.FS.removeDirAll l.dir
  catch
    | .noFileOrDirectory .. => pure ()
    | e => throw e

/-- Under stateLock, release the slot even when unlink fails. A retired
    cleanup obligation cannot authorize a write-back or replay an outcome. -/
private def endGrant (root : String) (st : State) (lease : Lease) : IO (Array Lease) := do
  let leases := st.leases.filter (·.tokenSha != lease.tokenSha)
  if !lease.dir.isEmpty then
    if let .error _ ← (cleanHostFiles root lease).toBaseIO then
      return leases.push { lease with retired := true, expires := 0 }
  return leases

/-- The harness can block. Fence only its grant, never hold the account
    lock across an external command. Expiry cannot sweep an active writer. -/
private def withHostFiles {α : Type} (root digest : String) (act : IO α) : IO (Option α) := do
  let acquired ← stateLock.atomically do
    if (← hostFileOwners.get).contains digest then return false
    unless (← load root).leases.any (fun l => l.tokenSha == digest && !l.retired && !l.dir.isEmpty) do
      return false
    hostFileOwners.modify (·.push digest)
    return true
  if !acquired then return none
  try some <$> act
  finally stateLock.atomically do hostFileOwners.modify (·.filter (· != digest))

private def dropHost (root mission jobId : String) (token? : Option String) : IO Unit :=
  stateLock.atomically do
    let st ← load root
    let some l := st.leases.find? (fun l => l.mission == mission && l.jobId == jobId &&
        !l.dir.isEmpty && token?.all (fun token => sha token == l.tokenSha)) | return ()
    if (← hostFileOwners.get).contains l.tokenSha then
      -- The owner observes retirement before returning and removes the files.
      save root { st with leases := st.leases.map fun cur =>
        if cur.tokenSha == l.tokenSha then { cur with retired := true } else cur }
      return
    let leases ← endGrant root st l
    save root { st with leases }

/-- A prepared host launch was rejected before starting. Never record a provider outcome. -/
def abandonHostTurn (root mission : String) (generation : UInt64) : IO Unit :=
  dropHost root mission s!"local-{mission}-{generation}" none

/-- Definitive refusal or superseded completion. No provider outcome for unstarted jobs. -/
def abandonRemoteTurn (root mission jobId : String) : IO Unit := do
  if jobId.isEmpty then return
  stateLock.atomically do
    let st ← load root
    let leases := st.leases.filter fun l => !(l.mission == mission && l.jobId == jobId && l.dir.isEmpty)
    if leases.size < st.leases.size then save root { st with leases }

/-- Only unbound local grants may replace one another before expiry. A node grant
    precedes durable admission, so it must never displace another job on refusal. -/
def lend (root mission account harness : String) (clock : IO Nat) (dir bin : String := "")
    (ttl : Nat := 6 * 3600) (jobId : String := "") : IO (Except String (String × String)) := do
  let token ← newToken
  -- Availability can change during VPN setup. Check again at the actual
  -- lending boundary. A refused replacement must preserve any existing turn.
  stateLock.atomically do
    let st ← load root
    let now ← clock
    -- A host callback still owns its per-mission directory until cleanup,
    -- even if the user reconnected. Do not let a new setup overwrite it.
    let owners ← hostFileOwners.get
    let protectedFile := fun (l : Lease) => owners.contains l.tokenSha
    if st.leases.any (fun l => protectedFile l && (l.mission == mission || l.dir == dir ||
        (!l.retired && l.account == account && l.harness == harness))) then
      return .error "google_ai_plan_login_in_use"
    if st.leases.any (fun l => l.expires > now &&
        ((!dir.isEmpty && l.dir == dir) || (l.mission == mission &&
          (!l.dir.isEmpty || (!l.retired && (!l.jobId.isEmpty || !jobId.isEmpty)))))) then
      return .error "google_ai_plan_login_in_use"
    let live := st.leases.filter fun l => (l.expires > now || protectedFile l) && l.mission != mission
    let view := { st with leases := live }
    if harness != "opencode" && leased view account harness now then return .error "google_ai_plan_login_in_use"
    unless usable view account harness now do return .error "google_ai_plan_login_unavailable"
    let .ok login ← OrbCore.Managed.openPlanLogin root (slotOf account harness)
      | return .error "google_ai_plan_login_unavailable"
    -- Keep failed cleanups for another sweep, blocking only the affected directory.
    let mut retained := live
    for l in st.leases do
      if !l.dir.isEmpty && l.expires ≤ now && !protectedFile l then
        try cleanHostFiles root l
        catch _ =>
          if l.dir == dir then return .error "google_ai_plan_dir_unavailable"
          retained := retained.push l
    let lease : Lease := { mission, account, harness, jobId, tokenSha := sha token, startedAt := now, expires := now + ttl, dir, bin }
    save root { st with leases := retained.push lease }
    return .ok (login, token)

def leaseFor? (st : State) (token : String) (now : Nat) : Option Lease :=
  let h := sha token
  st.leases.find? fun l => !l.retired && l.expires > now && l.tokenSha == h

/-- Keep the sign-in a turn's harness left behind (it refreshes and rewrites it), unless the user
    disconnected or signed in again since the turn began. -/
def storeBack (root : String) (lease : Lease) (raw : String) : IO (Except String Unit) := do
  let some login := OrbBin.GoogleAiPlan.loginOf? lease.harness raw | return .error "google_ai_plan_login_unreadable"
  stateLock.atomically do
    let st ← load root
    match findLogin? st lease.account lease.harness with
    | some l =>
      unless l.connectedAt ≤ lease.startedAt && st.leases.any (fun current =>
          !current.retired && !current.stale && current.tokenSha == lease.tokenSha && current.mission == lease.mission) do
        return .error "google_ai_plan_login_replaced"
      let slot := slotOf lease.account lease.harness
      if lease.harness == "opencode" then
        let .ok previous ← OrbCore.Managed.openPlanLogin root slot
          | return .error "google_ai_plan_login_unavailable"
        if previous == login then return .ok ()
        -- Fence earlier copies before replacing the sealed value. A no-op export
        -- must not prevent a sibling from publishing a real refresh.
        let leases := st.leases.map fun cur =>
          if cur.account == lease.account && cur.harness == lease.harness && cur.tokenSha != lease.tokenSha
          then { cur with stale := true } else cur
        save root { st with leases }
      return (← OrbCore.Managed.sealPlanLogin root slot login)
    | none => return .error "google_ai_plan_login_removed"

/-- A turn of `mission` ended with `err?` (`none`: it succeeded): record what that says about the
    lent sign-in and end the lease. -/
def finish (root mission : String) (err? : Option String) (now : Nat)
    (expected? : Option Lease := none) (jobId : String := "") : IO (Option Lease) :=
  stateLock.atomically do
    let st ← load root
    let some lease := st.leases.find? (fun l => l.mission == mission && l.jobId == jobId &&
        expected?.all (·.tokenSha == l.tokenSha)) | return none
    if (← hostFileOwners.get).contains lease.tokenSha then return none
    let valid := !lease.retired && lease.expires > now
    let result := if valid then OrbBin.GoogleAiPlan.classify? err? else none
    let logins := match result with
      | none => st.logins
      | some outcome => st.logins.map fun l =>
        if l.account != lease.account || l.harness != lease.harness then l
        else if l.harness == "opencode" && outcome.1 != .monthly &&
            (lease.stale || blocking l.status || l.parkedUntil > now) then l
        else applyOutcome l now outcome
    let leases ← endGrant root st lease
    save root { logins, leases }
    return if valid then some lease else none

/-- `PUT /api/google-ai-plan/turn-login` from the machine that ran a turn, authorised by the
    turn's lease token alone: `login_b64` (what the harness left behind) is kept, and `finished`
    (with `error`, a string or null) ends the lease. Answers no secret. -/
def handleTurnLogin (root token : String) (body : JVal) (now : Nat) : IO (Nat × JVal) := do
  let st ← load root
  let some lease := leaseFor? st token now
    | return (401, .obj #[("error", .str "google_ai_plan_lease_unknown")])
  let mut stored := false
  if let some b64 := body.fieldStr? "login_b64" then
    if let some raw := (OrbBin.PosixExt.base64Decode? b64.trimAscii.toString).bind String.fromUTF8? then
      stored := (← storeBack root lease raw).isOk
  if body.fieldBool? "finished" == some true then
    let err? := (body.fieldStr? "error").map (·.trimAscii.toString) |>.filter (!·.isEmpty)
    discard <| finish root lease.mission err? now (some lease) (jobId := lease.jobId)
  return (200, .obj #[("stored", .bool stored)])

/-! ## Turns on Core's host -/

private def hostCacheDir (root : String) : String := s!"{root}/core-turns/google-ai-plan/opencode-cache"

/-- The OpenCode or Pi binary on Core at the plan's minimum version: `opencode-v2` before
    `opencode` (nodes keep OpenCode 1.x as `opencode`), `pi`. -/
private def findHarnessBinary? (harness : String) : IO (Except String String) := do
  let names := if harness == "opencode" then #["opencode-v2", "opencode"] else #[harness]
  let min := OrbBin.GoogleAiPlan.minVersion harness
  for n in names do
    if let some p ← OrbBin.ClaudeControl.resolveHarnessBinary? n then
      let out? ← try some <$> IO.Process.output { cmd := p, args := #["--version"] } catch _ => pure none
      if let some o := out? then
        if (OrbBin.GoogleAiPlan.parseVersion? (o.stdout ++ " " ++ o.stderr)).any (OrbBin.GoogleAiPlan.versionAtLeast · min) then
          return .ok p
  let want := String.intercalate "." (min.map toString)
  return .error s!"{OrbBin.GoogleAiPlan.harnessName harness} {want} or newer is not installed on Orb Core ({String.intercalate " or " names.toList}). See docs/harnesses/google-ai-plan.md."

/-- How long a found harness binary is trusted without asking it for its version again. -/
def binaryCacheMs : Nat := 600000

/-- The OpenCode or Pi binary Core runs plan sign-ins and Core-host plan turns with
    (`findHarnessBinary?`), remembered for `binaryCacheMs`. -/
def harnessBinary? (harness : String) : IO (Except String String) := do
  let nowMs ← IO.monoMsNow
  if let some (_, path, foundAt) := (← binaryCache.get).find? (·.1 == harness) then
    if nowMs < foundAt + binaryCacheMs then return .ok path
  match ← findHarnessBinary? harness with
  | .ok path =>
    binaryCache.modify fun xs => (xs.filter (·.1 != harness)).push (harness, path, nowMs)
    return .ok path
  | .error e => return .error e

/-- Give a turn of `mission` on Core's host the sign-in of `harness` on `account`: Pi's agent
    directory (kept per mission for its sessions) with an `auth.json` holding only that sign-in, or
    a fresh OpenCode data directory with it imported. Returns the harness's environment;
    `finishHostTurn` reads the sign-in back and removes it. -/
def prepareHostTurn (root mission account harness bin : String) (clock : IO Nat) (generation : UInt64) :
    IO (Except String (Array (String × String))) := do
  let safe := safeSegment mission
  if safe.isEmpty then return .error "invalid_mission_id"
  let dir := s!"{root}/core-turns/google-ai-plan/{harness}/{safe}"
  let (login, token) ← match ← lend root mission account harness clock dir bin
      (jobId := s!"local-{mission}-{generation}") with
    | .ok l => pure l
    | .error e => return .error e
  let setup : IO (Except String (Array (String × String))) := do
    if harness == "opencode" then
      try IO.FS.removeDirAll dir catch _ => pure ()
    for d in #[dir, s!"{dir}/data", s!"{dir}/config", s!"{dir}/state", hostCacheDir root] do
      if let .error _ ← OrbBin.PosixExt.ensurePrivateDir0700 d then
        return .error "google_ai_plan_dir_unavailable"
    let some file := OrbBin.GoogleAiPlan.loginFile? harness login | return .error "google_ai_plan_login_unreadable"
    if harness == "pi" then
      if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 (System.FilePath.mk dir / "auth.json") file.toUTF8 then
        return .error "google_ai_plan_dir_unavailable"
      return .ok #[("PI_CODING_AGENT_DIR", dir)]
    let env := OrbBin.GoogleAiPlan.openCodeEnv dir (hostCacheDir root)
    let path := System.FilePath.mk dir / "login.json"
    if let .error _ ← OrbBin.PosixExt.writeAtomicPrivate0600 path file.toUTF8 then
      return .error "google_ai_plan_dir_unavailable"
    let out? ← try some <$> IO.Process.output {
        cmd := bin
        args := #["auth", "import", path.toString, "--standalone"]
        env := env.map fun (k, v) => (k, some v) } catch _ => pure none
    try IO.FS.removeFile path catch _ => pure ()
    unless out?.any (·.exitCode == 0) do return .error "OpenCode could not import the Google AI Ultra plan sign-in."
    return .ok env
  let result ← try
    let result ← withHostFiles root (sha token) setup
    if (leaseFor? (← load root) token (← clock)).isNone then
      pure (.error "google_ai_plan_login_unavailable")
    else pure (result.getD (.error "google_ai_plan_login_unavailable"))
  catch _ => pure (.error "google_ai_plan_dir_unavailable")
  if !result.isOk then dropHost root mission s!"local-{mission}-{generation}" (some token)
  return result

/-- What the harness of a Core-host turn left behind: Pi's `auth.json`, or OpenCode's export. -/
private def readBack (root : String) (lease : Lease) : IO (Option String) := do
  if lease.harness == "pi" then
    try some <$> IO.FS.readFile (System.FilePath.mk lease.dir / "auth.json") catch _ => pure none
  else
    let out? ← try some <$> IO.Process.output {
        cmd := lease.bin
        args := #["auth", "export", "google-ai-plan", "--standalone"]
        env := (OrbBin.GoogleAiPlan.openCodeEnv lease.dir (hostCacheDir root)).map fun (k, v) => (k, some v) } catch _ => pure none
    return (out?.filter (·.exitCode == 0)).map (·.stdout)

/-- After a turn on Core's host (any turn: a no-op without a plan lease): keep the sign-in the
    harness refreshed, remove it from the turn's directory, and record the turn's outcome. -/
def finishHostTurn (root mission : String) (err? : Option String) (now : Nat) (generation : UInt64) : IO Bool := do
  let st ← load root
  let jobId := s!"local-{mission}-{generation}"
  let some lease := st.leases.find? (fun l => l.mission == mission && l.jobId == jobId) | return false
  if lease.dir.isEmpty then return false
  if !lease.retired && lease.expires > now then
    if let some (some raw) ← withHostFiles root lease.tokenSha (readBack root lease) then
      discard <| storeBack root lease raw
  -- finish checks identity, cleans files and settles under the same lock.
  let ended? ← finish root mission err? now (some lease) (jobId := jobId)
  return ended?.isSome

/-! ## Signing in on Core -/

/-- How long a sign-in waits for its pasted address. -/
def signInTtlSecs : Nat := 900

/-- Environment of a sign-in: every directory the harness writes is the sign-in's own, the browser
    is never opened on Core, and Google sees the account's VPN exit (`proxyEnv`). -/
def signInEnv (dir : String) (proxyEnv : Array (String × String)) : Array (String × String) :=
  #[("HOME", dir), ("XDG_DATA_HOME", s!"{dir}/data"), ("XDG_CONFIG_HOME", s!"{dir}/config"),
    ("XDG_CACHE_HOME", s!"{dir}/cache"), ("XDG_STATE_HOME", s!"{dir}/state"),
    ("XDG_RUNTIME_DIR", s!"{dir}/run"), ("PI_CODING_AGENT_DIR", s!"{dir}/pi"),
    ("BROWSER", "/bin/true"), ("TERM", "dumb"), ("NO_COLOR", "1"), ("SHELL", "/bin/sh")] ++ proxyEnv

/-- The command `script` runs: a wide terminal (so the link is printed on one line), then the
    harness's login. -/
def signInCommand (bin : String) (args : Array String) : String :=
  "stty cols 4000 rows 50 2>/dev/null; exec " ++
    String.intercalate " " ((#[bin] ++ args).toList.map OrbBin.PosixExt.shellSingleQuote)

/-- Collect the harness's output line by line. `Handle.read n` waits for `n` bytes or the end, and
    the harness prints its link and then waits for the paste, so a fixed-size read never returns;
    each line it prints (the link's included) ends with a newline. -/
private def pumpOutput (child : SignInChild) (out : IO.Ref String) : IO Unit := do
  repeat
    let line ← try child.stdout.getLine catch _ => pure ""
    if line.isEmpty then break
    out.modify fun s => if s.length > 65536 then s else s ++ line

/-- Poll `check` every 200 ms for up to `secs`. -/
def waitFor {α : Type} (secs : Nat) (check : IO (Option α)) : IO (Option α) := do
  for _ in [0:secs * 5] do
    if let some a ← check then return some a
    IO.sleep 200
  check

private def removeDir (dir : String) : IO Unit :=
  try IO.FS.removeDirAll dir catch _ => pure ()

private def stopSignIn (s : SignIn) : IO Unit := do
  try
    if (← s.child.tryWait).isNone then
      s.child.kill
      discard s.child.wait
  catch _ => pure ()
  removeDir s.dir

/-- Stop sign-ins nobody finished in time. -/
def sweepSignIns (now : Nat) : IO Unit := do
  let stale ← signIns.atomically do
    let xs ← get
    set (xs.filter fun s => now < s.startedAt + signInTtlSecs)
    return xs.filter fun s => now ≥ s.startedAt + signInTtlSecs
  for s in stale do stopSignIn s

private def takeSignIn (id userId : String) (admin : Bool) : IO (Option SignIn) :=
  signIns.atomically do
    let xs ← get
    match xs.find? fun s => s.id == id && (admin || s.userId == userId) with
    | none => return none
    | some s =>
      set (xs.filter (·.id != id))
      return some s

/-- Start the harness's sign-in for `account` (Google's link and the sign-in's id). `bin` is the
    harness binary (`harnessBinary?`); `launcher` runs `script` (tests pass a fake). -/
def startSignIn (root account harness userId bin : String) (proxyEnv : Array (String × String))
    (now : Nat) (launcher : String := "script") (urlWaitSecs : Nat := 40) : IO (Except String (String × String)) := do
  let some args := OrbBin.GoogleAiPlan.signInArgs? harness | return .error "unsupported_harness"
  sweepSignIns now
  let id ← OrbBin.PosixExt.newUuidV4
  let dir := s!"{root}/google-ai-plan/sign-in/{safeSegment id}"
  for d in #[dir, s!"{dir}/data", s!"{dir}/config", s!"{dir}/cache", s!"{dir}/state", s!"{dir}/run", s!"{dir}/pi"] do
    if let .error _ ← OrbBin.PosixExt.ensurePrivateDir0700 d then return .error "google_ai_plan_dir_unavailable"
  let spawned ← try
      some <$> IO.Process.spawn {
        cmd := launcher
        args := #["-q", "-e", "-f", "-c", signInCommand bin args, "/dev/null"]
        cwd := some (System.FilePath.mk dir)
        env := (signInEnv dir proxyEnv).map fun (k, v) => (k, some v)
        stdin := .piped
        stdout := .piped
        stderr := .null }
    catch _ => pure none
  let some raw := spawned
    | removeDir dir; return .error "Orb Core could not start the sign-in (`script` from util-linux is required)."
  let (input, child) ← raw.takeStdin
  let output ← IO.mkRef ""
  let phase ← IO.mkRef ("waiting", "")
  discard <| IO.asTask (prio := .dedicated) (pumpOutput child output)
  let s : SignIn := { id, account, harness, userId, dir, bin, url := "", startedAt := now, input, child, output, phase }
  let found ← waitFor urlWaitSecs do
    if let some u := OrbBin.GoogleAiPlan.signInUrl? (← output.get) then return some u
    if (← s.child.tryWait).isSome then return some ""
    return none
  match found with
  | some url =>
    if url.isEmpty then
      let why := OrbBin.GoogleAiPlan.failureLine (← output.get)
      stopSignIn s
      return .error s!"{OrbBin.GoogleAiPlan.harnessName harness} did not start its Google sign-in: {why}"
    signIns.atomically (modify (·.push { s with url }))
    return .ok (id, url)
  | none =>
    stopSignIn s
    return .error s!"{OrbBin.GoogleAiPlan.harnessName harness} printed no Google sign-in link."

/-- What a finished sign-in left in its directory: Pi's `auth.json`, or OpenCode's export. -/
private def signInLogin (s : SignIn) : IO (Option String) := do
  if s.harness == "pi" then
    try some <$> IO.FS.readFile (System.FilePath.mk s.dir / "pi" / "auth.json") catch _ => pure none
  else
    let out? ← try some <$> IO.Process.output {
        cmd := s.bin
        args := #["auth", "export", "google-ai-plan", "--standalone"]
        env := (signInEnv s.dir #[]).map fun (k, v) => (k, some v) } catch _ => pure none
    return (out?.filter (·.exitCode == 0)).map (·.stdout)

private def findSignIn (id userId : String) (admin : Bool) : IO (Option SignIn) :=
  signIns.atomically do
    return (← get).find? fun s => s.id == id && (admin || s.userId == userId)

/-- Where sign-in `id` stands (`SignIn.phase`), or `none` once it expired or was cancelled. -/
def signInStatus (id userId : String) (admin : Bool) : IO (Option (String × String)) := do
  let some s ← findSignIn id userId admin | return none
  return some (← s.phase.get)

/-- The rest of a sign-in after the paste, in the background: wait for the harness to exchange the
    code, keep the sign-in it wrote for the account, stop it and remove its directory. -/
private def completeSignIn (root : String) (s : SignIn) (now exitWaitSecs : Nat) (onConnected : IO Unit) : IO Unit := do
  let code? ← waitFor exitWaitSecs s.child.tryWait
  let out ← s.output.get
  let result : Except String Unit ← do
    match code? with
    | none => pure (.error "The sign-in did not finish in time. Start again.")
    | some code =>
      -- `return` here would leave `completeSignIn` itself (an `IO Unit`): answer with `pure`.
      if code != 0 then pure (.error (OrbBin.GoogleAiPlan.failureLine out))
      else
        let raw? ← signInLogin s
        match raw?.bind (OrbBin.GoogleAiPlan.loginOf? s.harness) with
        | none => pure (.error s!"{OrbBin.GoogleAiPlan.harnessName s.harness} finished without a Google AI Ultra plan sign-in.")
        | some login => connect root s.account s.harness login now
  stopSignIn s
  match result with
  | .ok () =>
    s.phase.set ("completed", "Connected")
    onConnected
  | .error e => s.phase.set ("failed", e)

/-- Finish sign-in `id` with the address the user pasted: type it into the harness and answer at
    once (`completing`); the harness exchanges the code in the background (`completeSignIn`), and
    `signInStatus` says how it ended. A paste that is not this sign-in's redirect is refused before
    the harness sees it, and the sign-in keeps waiting. A second paste answers the phase it is in. -/
def submitSignIn (root id userId pasted : String) (admin : Bool) (now : Nat) (exitWaitSecs : Nat := 90)
    (onConnected : IO Unit := pure ()) : IO (Except String String) := do
  let some s ← findSignIn id userId admin | return .error "This sign-in expired. Start again."
  let some url := OrbBin.GoogleAiPlan.acceptRedirect? s.url pasted
    | return .error "Paste the whole address your browser ended on after signing in (http://127.0.0.1:…/…?code=…&state=…), from this sign-in."
  -- One paste per sign-in: the phase moves under the registry's lock.
  let prior ← signIns.atomically do
    let (phase, _) ← s.phase.get
    if phase == "waiting" then s.phase.set ("completing", "")
    return phase
  if prior != "waiting" then return .ok prior
  try
    -- Enter is `\r` on a terminal: OpenCode's paste prompt is a raw-mode text field that ignores
    -- `\n` (the address was typed but never submitted, and the request timed out); Pi accepts both.
    s.input.putStr (url ++ "\r")
    s.input.flush
  catch _ => pure ()
  discard <| IO.asTask (prio := .dedicated) (completeSignIn root s now exitWaitSecs onConnected)
  return .ok "completing"

def cancelSignIn (id userId : String) (admin : Bool) : IO Unit := do
  if let some s ← takeSignIn id userId admin then stopSignIn s

end OrbCore.GoogleAiPlanAccounts
