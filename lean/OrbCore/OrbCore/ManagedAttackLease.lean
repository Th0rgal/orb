/- Nix-only Attack Compute launch journal. No public RPC or mission access.
   Inputs come from the trusted admission service, never from SSH frames.
   A committed claim is spent even if the caller loses the HTTP response. -/
import OrbBin.Json

namespace OrbCore.ManagedAttackLease

open OrbBin.Json

inductive Pool where
  | qualification
  | production
  deriving BEq

def Pool.name : Pool → String
  | .qualification => "qualification"
  | .production => "production"

def Pool.memoryGiB : Pool → Nat
  | .qualification => 64
  | .production => 128

structure Reservation where
  owner : String
  request : String
  pool : Pool
  issued : Nat
  validUntil : Nat
  deadline : Nat
  available : Nat
  ceiling : Nat
  ancillary : Nat
  prepaidOnly : Bool
  enforcedExpiry : Bool
  enforcedCeiling : Bool

private def validRequest (key : String) : Bool :=
  key.length == 64 && key.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f'))

private def validMachine (machine : String) : Bool :=
  !machine.isEmpty && machine.length ≤ 128 &&
    machine.all (fun c => c.isAlphanum || c == '_' || c == '-')

def valid (r : Reservation) (now : Nat) : Bool :=
  let seconds := r.deadline - r.issued
  let cpu := (32 * 300 * seconds + 3599) / 3600
  let memory := (r.pool.memoryGiB * 20 * seconds + 3599) / 3600
  validRequest r.request && !r.owner.trimAscii.isEmpty && r.owner.length ≤ 128 &&
    r.prepaidOnly && r.enforcedExpiry && r.enforcedCeiling &&
    r.issued ≤ now && now < r.validUntil && now < r.deadline && seconds ≤ 3600 &&
    r.issued / 86400 == (r.deadline - 1) / 86400 &&
    cpu + memory + r.ancillary ≤ r.ceiling && r.ceiling ≤ r.available &&
    r.ceiling ≤ 30000 && r.available ≤ 9007199254740991 && r.deadline ≤ 9007199254740991

def createSql : String :=
  "CREATE TABLE IF NOT EXISTS managed_attack_nix(" ++
  "request TEXT PRIMARY KEY,owner TEXT NOT NULL,pool TEXT NOT NULL,day INTEGER NOT NULL," ++
  "deadline INTEGER NOT NULL,held INTEGER NOT NULL,machine TEXT UNIQUE," ++
  "last_busy INTEGER,generation INTEGER NOT NULL DEFAULT 0,draining INTEGER NOT NULL DEFAULT 0," ++
  "bootstrap_pin TEXT,receipt TEXT UNIQUE,actual INTEGER CHECK(actual>=0)," ++
  "CHECK((receipt IS NULL)=(actual IS NULL)));"

-- This single statement decides and claims. Every outstanding request counts,
-- including unbound launches and production reservations from an earlier day.
def claimSql : String :=
  "INSERT INTO managed_attack_nix(request,owner,pool,day,deadline,held,generation,draining,last_busy,bootstrap_pin) " ++
  "SELECT ?1,?2,?3,?4,?5,?6,0,0,NULL,NULL WHERE " ++
  "NOT EXISTS(SELECT 1 FROM managed_attack_nix WHERE actual>held) AND " ++
  "(SELECT COUNT(*) FROM managed_attack_nix WHERE actual IS NULL)<2 AND " ++
  "(SELECT COALESCE(SUM(held),0) FROM managed_attack_nix WHERE actual IS NULL)" ++
  "+CAST(?6 AS INTEGER)<=CAST(?7 AS INTEGER) AND " ++
  "(SELECT COALESCE(SUM(COALESCE(actual,held)),0) FROM managed_attack_nix " ++
  "WHERE pool=?3 AND (?3='qualification' OR day=CAST(?4 AS INTEGER) OR actual IS NULL))" ++
  "+CAST(?6 AS INTEGER)<=CASE WHEN ?3='qualification' THEN 30000 ELSE 10000 END " ++
  "ON CONFLICT(request) DO NOTHING RETURNING request;"

def bindSql : String :=
  "UPDATE managed_attack_nix SET machine=?3,last_busy=CAST(?4 AS INTEGER) WHERE request=?1 AND owner=?2 " ++
  "AND machine IS NULL AND actual IS NULL RETURNING request;"

def lookupSql : String :=
  "SELECT machine,deadline FROM managed_attack_nix WHERE request=?1 AND owner=?2 " ++
  "AND machine IS NOT NULL AND actual IS NULL;"

-- Odd generations reserve the entire worker. A stale completion cannot
-- release a later session, even across a restart.
private def activeRow : String :=
  " WHERE request=?1 AND owner=?2 AND machine=?3 AND actual IS NULL AND draining=0 "

private def acquireSql (extra : String) (update : String := "") : String :=
  "UPDATE managed_attack_nix SET generation=generation+1,last_busy=CAST(?4 AS INTEGER)" ++ update ++ activeRow ++
  extra ++ "AND generation%2=0 AND last_busy<=CAST(?4 AS INTEGER) AND last_busy+180>CAST(?4 AS INTEGER) " ++
  "AND deadline>=CAST(?5 AS INTEGER) AND NOT EXISTS " ++
  "(SELECT 1 FROM managed_attack_nix WHERE actual>held) RETURNING generation;"

def enterSql : String := acquireSql ""

def firstInstallSql : String :=
  acquireSql "AND generation=0 AND bootstrap_pin IS NULL AND pool='qualification' "
    ",bootstrap_pin='installing'"

def verifiedSessionSql : String :=
  acquireSql "AND pool='qualification' AND bootstrap_pin=?6 "

def installedSql : String :=
  "UPDATE managed_attack_nix SET generation=2,last_busy=CAST(?4 AS INTEGER),bootstrap_pin=?5" ++
  activeRow ++ "AND generation=1 AND bootstrap_pin='installing' AND pool='qualification' " ++
  "AND last_busy<=CAST(?4 AS INTEGER) AND deadline>CAST(?4 AS INTEGER) RETURNING request;"

def leaveSql : String :=
  "UPDATE managed_attack_nix SET generation=generation+1,last_busy=CAST(?4 AS INTEGER)" ++
  activeRow ++ "AND generation%2=1 AND generation=CAST(?5 AS INTEGER) " ++
  "AND last_busy<=CAST(?4 AS INTEGER) RETURNING request;"

def drainSql : String :=
  "UPDATE managed_attack_nix SET draining=1" ++ activeRow ++
  "AND generation%2=0 AND last_busy<=CAST(?4 AS INTEGER) AND " ++
  "(deadline<=CAST(?4 AS INTEGER) OR " ++
  "MAX(last_busy,CAST(?5 AS INTEGER))+180<=CAST(?4 AS INTEGER)) RETURNING request;"

def settleSql : String :=
  "UPDATE managed_attack_nix SET receipt=?4,actual=?5 " ++
  "WHERE request=?1 AND owner=?2 AND machine=?3 " ++
  "AND generation%2=0 AND (actual IS NULL OR (receipt=?4 AND actual=CAST(?5 AS INTEGER))) RETURNING request;"

abbrev Query := String → Array String → IO (Except String (Array (Array String)))

private def changed (query : Query) (sql : String) (params : Array String) : IO Bool := do
  let .ok rows ← query sql params | return false
  return rows.size == 2 && rows[1]? == some #[params[0]!]

def claim (query : Query) (r : Reservation) (now : Nat) : IO Bool := do
  if !valid r now then return false
  let .ok _ ← query createSql #[] | return false
  changed query claimSql #[r.request, r.owner, r.pool.name, toString (r.issued / 86400),
    toString r.deadline, toString r.ceiling, toString r.available]

structure Binding where
  machine : String
  deadline : Nat
  deriving BEq

/-- Recover a bound machine after restart, including expired leases for
    cleanup. A binding alone never authorizes a connection or a new POST. -/
def lookup (query : Query) (request owner : String) : IO (Option Binding) := do
  if !validRequest request || owner.trimAscii.isEmpty then return none
  let .ok rows ← query lookupSql #[request, owner] | return none
  let [_, row] := rows.toList | return none
  let [machine, raw] := row.toList | return none
  let some deadline := raw.toNat? | return none
  unless validMachine machine && deadline > 0 do return none
  return some {machine, deadline}

structure Activity where
  observed : Nat
  lastBusy : Nat
  channels : Nat
  uploads : Nat
  builds : Nat

private def quiet (sample : Activity) (now : Nat) : Bool :=
  sample.observed == now && sample.lastBusy ≤ now && now ≤ 9007199254740991 &&
    sample.channels == 0 && sample.uploads == 0 && sample.builds == 0

/-- Acquire before exposing a stream. The caller verifies placement and guest readiness. -/
def enter (query : Query) (request owner machine : String) (now finish : Nat) :
    IO (Option Nat) := do
  unless validRequest request && validMachine machine && now < finish &&
      finish ≤ 9007199254740991 do return none
  let .ok rows ← query enterSql #[request, owner, machine, toString now, toString finish]
    | return none
  let [_, row] := rows.toList | return none
  let [raw] := row.toList | return none
  return raw.toNat?

/-- A disconnected SSH client alone does not establish worker quiescence. -/
def leave (query : Query) (request owner machine : String) (generation now : Nat)
    (sample : Activity) : IO Bool := do
  unless quiet sample now && generation ≤ 9007199254740991 do return false
  changed query leaveSql #[request, owner, machine, toString now, toString generation]

def finishInstall (query : Query) (request owner machine pin : String) (now : Nat)
    (sample : Activity) : IO Bool := do
  unless quiet sample now && validRequest pin do return false
  changed query installedSql #[request, owner, machine, toString now, pin]

def enterVerified (query : Query) (request owner machine pin : String) (now finish : Nat) :
    IO (Option Nat) := do
  unless validRequest request && validMachine machine && validRequest pin &&
      now < finish && finish ≤ 9007199254740991 do return none
  let .ok rows ← query verifiedSessionSql
      #[request, owner, machine, toString now, toString finish, pin] | return none
  let [_, row] := rows.toList | return none
  let [raw] := row.toList | return none
  return raw.toNat?

def beginDrain (query : Query) (request owner machine : String) (now : Nat)
    (sample : Activity) : IO Bool := do
  unless validRequest request && validMachine machine && quiet sample now do return false
  changed query drainSql #[request, owner, machine, toString now, toString sample.lastBusy]

def body (seconds : Nat) (pool : Pool) : JVal := .obj #[
  ("os", .str "linux"), ("from", .str "ubuntu-24.04"),
  ("cpus", .nat 32), ("memory_mib", .nat (pool.memoryGiB * 1024)), ("gpu", .bool false),
  ("memory_snapshots", .bool false), ("ssh", .bool false),
  ("network", .obj #[("outbound", .str "none")]), ("timeout_ms", .nat (seconds * 1000))]

private def machineId (reply : JVal) : Option String := do
  let fields ← reply.asObj?
  if fields.any (·.1 == "error") then none else
    let [(_, value)] := (fields.filter (·.1 == "ok")).toList | none
    let details ← value.asObj?
    let [(_, .str machine)] := (details.filter (·.1 == "id")).toList | none
    if validMachine machine then some machine else none

/-- Only the winning durable claim may invoke POST. Do not retry unknown
    replies or refund a lease on the strength of an HTTP error alone. -/
def launchOnce (query : Query) (clock : IO Nat)
    (post : String → JVal → IO (Option JVal)) (r : Reservation) :
    IO (Except String String) := do
  try
    unless ← claim query r (← clock) do return .error "attack_claim_refused"
    let now ← clock
    unless valid r now do return .error "attack_expired_after_claim"
    let some reply ← post r.request (body (r.deadline - now) r.pool)
      | return .error "attack_launch_uncertain"
    let some machine := machineId reply | return .error "attack_launch_uncertain"
    unless ← changed query bindSql #[r.request, r.owner, machine, toString (← clock)] do
      return .error "attack_binding_uncertain"
    return .ok machine
  catch _ => return .error "attack_launch_uncertain"

/-- Call only on an authoritative terminal receipt including residual charges.
    Record overages in full. Subsequent admissions will freeze. -/
def settle (query : Query) (request owner machine receipt : String) (actual : Nat)
    (destroyed final : Bool) : IO Bool := do
  if !destroyed || !final || !validRequest request || !validMachine machine ||
      receipt.trimAscii.isEmpty || actual > 9007199254740991 then return false
  changed query settleSql #[request, owner, machine, receipt, toString actual]

end OrbCore.ManagedAttackLease
