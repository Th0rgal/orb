/-
  Orb.LifecycleEffectFence: Pure executable fencing gates for Category C2
  lifecycle effect safety (`0 import Lean`, `0 sorryAx`).

  Imported by both `Orb.LifecycleSpec` (formal proofs + two-sided mutant
  regressions) and `OrbCore.RemoteDispatch` (runtime dispatch, late-cancel,
  and archive fencing decision sites):
    - `admitRemoteDispatch`: prevents concurrent remote jobs on active/busy or
      archived missions and generation-mismatched dispatches (#2276).
    - `admitLateRemoteCancel`: prevents late remote cancellations from
      overwriting settled/terminal turns, newer generations, or mismatched
      job IDs (#2176).
    - `admitArchiveFence`: prevents archiving while a mission is busy, has
      live children, has unreaped Stop-claimed children (837f5a988), or has
      an accepted-but-uninserted turn (f7bec9812).
-/

namespace Orb.LifecycleEffectFence

/-- Mission statuses that currently own a live turn or live background work. -/
@[inline]
def isBusyMissionStatus (status : String) : Bool :=
  status == "active" || status == "pending" || status == "waiting_background"

/-- Mission statuses that have already been archived and cannot accept new turns. -/
@[inline]
def isArchivedMissionStatus (status : String) : Bool :=
  status == "acknowledged" || status == "archived"

/-- Mission statuses whose turn is already settled, parked, or terminal and must never be
    overwritten by a late remote cancellation (#2176). -/
@[inline]
def isSettledOrTerminalStatus (status : String) : Bool :=
  status == "completed" ||
  status == "awaiting_user" ||
  status == "acknowledged" ||
  status == "archived" ||
  status == "cancelled" ||
  status == "interrupted" ||
  status == "failed" ||
  status == "not_feasible" ||
  status == "paused" ||
  status == "blocked" ||
  status == "waiting_rate_limit"

/-- Pure fencing decision for remote turn dispatch (#2276).
    Admits dispatch iff `missionStatus` is non-empty, the mission is neither busy
    nor archived, no active remote job ID is held (`activeJobId == ""`), and the
    requested generation matches the durable mission generation (`missionGen == reqGen`). -/
@[inline]
def admitRemoteDispatch
    (missionStatus : String) (activeJobId : String) (missionGen reqGen : Nat) : Bool :=
  missionStatus != "" &&
  !isBusyMissionStatus missionStatus &&
  !isArchivedMissionStatus missionStatus &&
  activeJobId == "" &&
  missionGen == reqGen

/-- Pure fencing decision for late remote cancel settlement (#2176).
    Admits applying a remote cancel status transition iff the mission is still
    in a live/busy status (never settled/terminal), the cancel generation
    matches the current mission generation, `cancelJobId` is non-empty, and
    `cancelJobId` matches the mission's current job ID. -/
@[inline]
def admitLateRemoteCancel
    (missionStatus : String) (missionGen cancelGen : Nat)
    (currentJobId cancelJobId : String) : Bool :=
  isBusyMissionStatus missionStatus &&
  missionGen == cancelGen &&
  cancelJobId != "" &&
  currentJobId == cancelJobId

/-- Pure fencing decision for archiving a mission (837f5a988 / f7bec9812).
    Admits archive iff `missionStatus` is non-empty, the mission is not in a busy
    status, has zero live children, zero unreaped Stop-claimed children, and no
    accepted-but-uninserted turn pending. -/
@[inline]
def admitArchiveFence
    (missionStatus : String) (liveChildrenCount : Nat)
    (unreapedStopCount : Nat) (pendingTurnAccepted : Bool) : Bool :=
  missionStatus != "" &&
  !isBusyMissionStatus missionStatus &&
  liveChildrenCount == 0 &&
  unreapedStopCount == 0 &&
  !pendingTurnAccepted

end Orb.LifecycleEffectFence
