/-
  OrbCore.NodeLoginSync: push one account login to a remote node before a launch.

  A Core-selected Antigravity account runs only from its own node slot, so Core writes the login
  there (`PUT /managed-auth/antigravity?slot=<slot>&default=false`) before every dispatch. The
  write is retried on transient outcomes, serialized per (node, slot) so overlapping dispatches
  for one mission (a wake-up and the user's messages) never race, and a failure names its reason
  (`antigravity_login_sync_failed:<reason>`) without ever carrying the credential.
-/
import Std.Sync.Mutex
import OrbBin.Json

namespace OrbCore.NodeLoginSync

open OrbBin.Json

/-- One attempt's outcome, reduced to what is safe to log: never a body or a credential. -/
inductive Attempt where
  | ok
  /-- Non-2xx answer with the node's `error` code (empty when it sent none). -/
  | status (code : Nat) (nodeCode : String)
  /-- No answer: `timeout` or `transport`. -/
  | noAnswer (kind : String)
  deriving Repr, BEq, Inhabited

/-- Statuses worth another try: busy, locked, rate-limited, or a node-side fault. -/
def transientStatus (code : Nat) : Bool :=
  code == 408 || code == 409 || code == 423 || code == 425 || code == 429 || (500 ≤ code && code < 600)

/-- Node error codes that no retry can change. -/
def permanentNodeCode (nodeCode : String) : Bool :=
  nodeCode == "managed_auth_local_only" || nodeCode == "bad_request"

def Attempt.transient : Attempt → Bool
  | .ok => false
  | .status code nodeCode => transientStatus code && !permanentNodeCode nodeCode
  | .noAnswer _ => true

/-- `http_<status>[_<node code>]`, `timeout` or `transport`. -/
def Attempt.reason : Attempt → String
  | .ok => "ok"
  | .status code nodeCode => if nodeCode.isEmpty then s!"http_{code}" else s!"http_{code}_{nodeCode}"
  | .noAnswer kind => kind

/-- A node error code is short snake case; anything else is dropped rather than logged. -/
private def safeCode (s : String) : Bool :=
  1 ≤ s.length && s.length ≤ 48 && s.all (fun c => ('a' ≤ c && c ≤ 'z') || ('0' ≤ c && c ≤ '9') || c == '_')

/-- Classify one call result (`.error` = no HTTP answer; `.ok (status, body JSON)`). -/
def classify (r : Except String (Nat × Option JVal)) : Attempt :=
  match r with
  | .error e =>
    let l := e.toLower
    .noAnswer (if (l.splitOn "timed out").length > 1 || (l.splitOn "timeout").length > 1 then "timeout" else "transport")
  | .ok (code, jv?) =>
    if 200 ≤ code && code < 300 then .ok
    else
      let nodeCode := (jv?.bind (·.fieldStr? "error")).getD ""
      .status code (if safeCode nodeCode then nodeCode else "")

/-- Whether a reason produced by `Attempt.reason` was transient. -/
def reasonTransient (reason : String) : Bool :=
  if reason == "timeout" || reason == "transport" then true
  else if reason.startsWith "http_" then
    match ((reason.drop 5).toString.splitOn "_") with
    | code :: rest =>
      match code.toNat? with
      | some c => transientStatus c && !permanentNodeCode ("_".intercalate rest)
      | none => false
    | [] => false
  else false

def syncFailedPrefix : String := "antigravity_login_sync_failed:"

/-- A dispatch error a later retry can clear (today: a transient login sync failure). -/
def transientDispatchError (err : String) : Bool :=
  [syncFailedPrefix, "antigravity_vpn_login_sync_failed:"].any fun prefix_ =>
    err.startsWith prefix_ && reasonTransient (err.drop prefix_.length).toString

/-- Waits between tries: 3 tries inside about 2 s of backoff (plus each call's own timeout). -/
def retryDelaysMs : Array Nat := #[400, 1500]

/-- One lock per key, created on first use. Keys are `(node, slot)`, so the table stays small. -/
abbrev KeyedLocks := Std.Mutex (Array (String × Std.Mutex Unit))

def newKeyedLocks : IO KeyedLocks := Std.Mutex.new #[]

def lockFor (locks : KeyedLocks) (key : String) : IO (Std.Mutex Unit) :=
  locks.atomically do
    let xs ← get
    match xs.find? (·.1 == key) with
    | some (_, lk) => return lk
    | none =>
      let lk ← Std.Mutex.new ()
      set (xs.push (key, lk))
      return lk

initialize loginSyncLocks : KeyedLocks ← newKeyedLocks

/-- Run `attempt` under the key's lock, retrying transient outcomes after `retryDelaysMs`.
    `.error reason` on the last or a permanent outcome; `log` sees only redacted reasons. -/
def syncWithRetry (locks : KeyedLocks) (key : String) (attempt : IO Attempt)
    (sleepMs : Nat → IO Unit := fun ms => IO.sleep ms.toUInt32)
    (log : String → IO Unit := fun _ => pure ()) : IO (Except String Unit) := do
  let lk ← lockFor locks key
  lk.atomically do
    for tryNo in [0:retryDelaysMs.size + 1] do
      let a ← attempt
      if a == Attempt.ok then return .ok ()
      match retryDelaysMs[tryNo]? with
      | some d =>
        if a.transient then
          log s!"try {tryNo + 1} failed ({a.reason}); retrying in {d} ms"
          sleepMs d
        else
          log s!"try {tryNo + 1} failed ({a.reason}); not retryable"
          return .error a.reason
      | none =>
        log s!"try {tryNo + 1} failed ({a.reason}); giving up"
        return .error a.reason
    return .error "transport"

end OrbCore.NodeLoginSync
