/-!
# Job and run states (`docs/specs/job-and-run-states.md`)

The one definition of the states Core stores for a remote job (`remote_node_jobs.state`,
`remote_jobs.state`) and for a run (`mission_runs.execution_state`), and of every set of them a
query asks about. SQL takes its lists from the `…Sql` constants here and never spells one out.

A query keeps its own `IN` or `NOT IN`. A state this build does not know is in no list, so
`NOT IN finished` treats it as unfinished and `IN executing` does not treat it as running.
-/
namespace Orb.States

/-- A SQL list of string literals. State names contain no quote. -/
def sqlList (names : List String) : String :=
  "(" ++ String.intercalate "," (names.map fun n => "'" ++ n ++ "'") ++ ")"

inductive JobState where
  /-- Written before the request to the node: the node may or may not have the job. -/
  | submitting
  /-- The node's answer to the request was lost. -/
  | uncertain
  | queued
  | running
  /-- A stop was asked for and the node has not confirmed it. -/
  | cancelRequested
  /-- The node stopped answering. Nothing is known about the job itself. -/
  | unreachable
  | succeeded
  | failed
  | cancelled
  /-- Its machine is gone, a long search never found it, or the node says so after a restart. -/
  | lost
  /-- Read by two queries. No current code writes it. -/
  | launching
  /-- From older nodes: Core stores a node's word for a job that ended before a stop. -/
  | terminal
  | completed
  | aborted
  deriving Repr, DecidableEq

namespace JobState

def name : JobState → String
  | .submitting => "submitting"
  | .uncertain => "uncertain"
  | .queued => "queued"
  | .running => "running"
  | .cancelRequested => "cancel_requested"
  | .unreachable => "unreachable"
  | .succeeded => "succeeded"
  | .failed => "failed"
  | .cancelled => "cancelled"
  | .lost => "lost"
  | .launching => "launching"
  | .terminal => "terminal"
  | .completed => "completed"
  | .aborted => "aborted"

def all : List JobState :=
  [.submitting, .uncertain, .queued, .running, .cancelRequested, .unreachable,
   .succeeded, .failed, .cancelled, .lost, .launching, .terminal, .completed, .aborted]

/-- The job will never run again. -/
def finished : JobState → Bool
  | .succeeded | .failed | .cancelled | .lost | .terminal | .completed | .aborted => true
  | .submitting | .uncertain | .queued | .running | .cancelRequested | .unreachable
  | .launching => false

/-- It is not known whether the node ever received the job. -/
def unconfirmed : JobState → Bool
  | .submitting | .uncertain => true
  | _ => false

/-- The node has the job and last reported it as waiting or running. -/
def executing : JobState → Bool
  | .queued | .running => true
  | _ => false

/-- An ordinary stop is sent to the node. Stopping an unconfirmed job takes its own path, which
    first settles whether the node has it. -/
def stoppable (s : JobState) : Bool :=
  !s.finished && !s.unconfirmed && s != .cancelRequested

/-- Ended without an answer. -/
def endedWithoutResult : JobState → Bool
  | .failed | .cancelled | .aborted | .lost => true
  | _ => false

def select (p : JobState → Bool) : List String := (all.filter p).map name

def finishedSql : String := sqlList (select finished)
def unconfirmedSql : String := sqlList (select unconfirmed)
def executingSql : String := sqlList (select executing)
def notStoppableSql : String := sqlList (select (!stoppable ·))
def endedWithoutResultSql : String := sqlList (select endedWithoutResult)
/-- `terminal` says nothing about how the job ended, so it does not contradict a failure. -/
def maybeEndedWithoutResultSql : String := sqlList (select fun s => s.endedWithoutResult || s == .terminal)
/-- The ends Core's own poller writes. -/
def settledSql : String :=
  sqlList (select fun s => s == .succeeded || s == .failed || s == .cancelled || s == .lost)
def finishedOrUnconfirmedSql : String := sqlList (select fun s => s.finished || s.unconfirmed)
def finishedOrStoppingSql : String := sqlList (select fun s => s.finished || s == .cancelRequested)
/-- Ends with evidence from the job itself, which `lost` has not. -/
def finishedExceptLostSql : String := sqlList (select fun s => s.finished && s != .lost)
def finishedExceptCancelledSql : String := sqlList (select fun s => s.finished && s != .cancelled)
def cancelledOrLostSql : String := sqlList (select fun s => s == .cancelled || s == .lost)
def executingOrUnreachableSql : String := sqlList (select fun s => s.executing || s == .unreachable)
def executingOrSubmittingSql : String := sqlList (select fun s => s.executing || s == .submitting)
def executingOrLaunchingSql : String := sqlList (select fun s => s.executing || s == .launching)
/-- An operator may force one job at a time onto a busy node. A job in one of these states no
    longer holds that place. Counted per node, so separate from `allowsNewJobSql`. -/
def freesOperatorSlotSql : String := sqlList (select fun s => s.finished || s == .unreachable)
/-- States that let a mission start another job. `unreachable` is among them although the first job
    may still be running: `docs/specs/job-and-run-states.md` records this as the next fix. -/
def allowsNewJobSql : String := sqlList (select fun s => s.finished || s == .unreachable)
def allowsNewJobOrStoppingSql : String :=
  sqlList (select fun s => s.finished || s == .unreachable || s == .cancelRequested)

/-- `all` leaves no state out, so no generated list can forget one. -/
theorem mem_all (s : JobState) : s ∈ all := by cases s <;> decide

theorem all_nodup : all.Nodup := by decide

theorem name_injective {a b : JobState} (h : a.name = b.name) : a = b := by
  cases a <;> cases b <;> first | rfl | (exact absurd h (by decide))

/-- A generated list names exactly the states its predicate accepts. -/
theorem mem_select (p : JobState → Bool) (s : JobState) : s.name ∈ select p ↔ p s = true := by
  constructor
  · intro h
    obtain ⟨t, ht, hn⟩ := List.mem_map.mp h
    exact name_injective hn ▸ (List.mem_filter.mp ht).2
  · intro h
    exact List.mem_map.mpr ⟨s, List.mem_filter.mpr ⟨mem_all s, h⟩, rfl⟩

/-- A job the node may not have is unfinished, and the ordinary stop leaves it alone. -/
theorem unconfirmed_is_live (s : JobState) (h : s.unconfirmed = true) :
    s.finished = false ∧ s.stoppable = false := by
  cases s <;> first | exact ⟨rfl, rfl⟩ | exact absurd h (by decide)

end JobState

/-- `mission_runs.execution_state`. -/
inductive RunState where
  | claimed
  | running
  | terminal
  | completed
  | failed
  | aborted
  | cancelled
  | stopped
  | interrupted
  deriving Repr, DecidableEq

namespace RunState

def name : RunState → String
  | .claimed => "claimed"
  | .running => "running"
  | .terminal => "terminal"
  | .completed => "completed"
  | .failed => "failed"
  | .aborted => "aborted"
  | .cancelled => "cancelled"
  | .stopped => "stopped"
  | .interrupted => "interrupted"

def all : List RunState :=
  [.claimed, .running, .terminal, .completed, .failed, .aborted, .cancelled, .stopped, .interrupted]

/-- The run is over. -/
def finished : RunState → Bool
  | .terminal | .completed | .failed | .aborted => true
  | .claimed | .running | .cancelled | .stopped | .interrupted => false

/-- Over, counting the names only older builds wrote. -/
def finishedOrLegacy : RunState → Bool
  | .cancelled | .stopped | .interrupted => true
  | s => s.finished

def select (p : RunState → Bool) : List String := (all.filter p).map name

def finishedSql : String := sqlList (select finished)
def finishedOrLegacySql : String := sqlList (select finishedOrLegacy)
/-- Runs the count of live writers skips. It counts an `aborted` run and skips a `cancelled` one,
    unlike `finished`. Kept as it was. -/
def notWritingSql : String :=
  sqlList (select fun s => (s.finished && s != .aborted) || s == .cancelled)

theorem mem_all (s : RunState) : s ∈ all := by cases s <;> decide

theorem all_nodup : all.Nodup := by decide

theorem name_injective {a b : RunState} (h : a.name = b.name) : a = b := by
  cases a <;> cases b <;> first | rfl | (exact absurd h (by decide))

theorem mem_select (p : RunState → Bool) (s : RunState) : s.name ∈ select p ↔ p s = true := by
  constructor
  · intro h
    obtain ⟨t, ht, hn⟩ := List.mem_map.mp h
    exact name_injective hn ▸ (List.mem_filter.mp ht).2
  · intro h
    exact List.mem_map.mpr ⟨s, List.mem_filter.mpr ⟨mem_all s, h⟩, rfl⟩

end RunState

/-! The exact SQL, so that a change of meaning shows up in review. -/

#guard JobState.finishedSql == "('succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.unconfirmedSql == "('submitting','uncertain')"
#guard JobState.executingSql == "('queued','running')"
#guard JobState.notStoppableSql ==
  "('submitting','uncertain','cancel_requested','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.endedWithoutResultSql == "('failed','cancelled','lost','aborted')"
#guard JobState.maybeEndedWithoutResultSql == "('failed','cancelled','lost','terminal','aborted')"
#guard JobState.settledSql == "('succeeded','failed','cancelled','lost')"
#guard JobState.finishedOrUnconfirmedSql ==
  "('submitting','uncertain','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.finishedOrStoppingSql ==
  "('cancel_requested','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.finishedExceptLostSql == "('succeeded','failed','cancelled','terminal','completed','aborted')"
#guard JobState.finishedExceptCancelledSql == "('succeeded','failed','lost','terminal','completed','aborted')"
#guard JobState.cancelledOrLostSql == "('cancelled','lost')"
#guard JobState.executingOrUnreachableSql == "('queued','running','unreachable')"
#guard JobState.executingOrSubmittingSql == "('submitting','queued','running')"
#guard JobState.executingOrLaunchingSql == "('queued','running','launching')"
#guard JobState.freesOperatorSlotSql ==
  "('unreachable','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.allowsNewJobOrStoppingSql ==
  "('cancel_requested','unreachable','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard JobState.allowsNewJobSql ==
  "('unreachable','succeeded','failed','cancelled','lost','terminal','completed','aborted')"
#guard RunState.finishedSql == "('terminal','completed','failed','aborted')"
#guard RunState.finishedOrLegacySql ==
  "('terminal','completed','failed','aborted','cancelled','stopped','interrupted')"
#guard RunState.notWritingSql == "('terminal','completed','failed','cancelled')"

end Orb.States
