# Job and run states

`lean/Orb/States.lean` defines the states Core stores for a remote job
(`remote_node_jobs.state`, `remote_jobs.state`) and for a run
(`mission_runs.execution_state`), and every set of them that a query asks about. The node's
own `jobs` table has its own, smaller set in `lean/OrbNode/OrbNode/Store.lean`.

## Rules

1. A query takes its list from a `…Sql` constant. It never spells one out. The same list written
   by hand in many queries is how two parts of Core came to disagree about one job.
2. A set is named after the question it answers ("finished", "a stop can be sent"), and each
   query keeps its own `IN` or `NOT IN`.
3. A state this build does not know is in no set. `NOT IN finished` therefore treats it as
   unfinished, which is the safe side after a rollback.
4. A new state is added to the type. Lean then asks for its name and for an answer in `finished`,
   and the proof that `all` is complete fails until it is listed.

## Job states

| State | Meaning | Finished |
| --- | --- | --- |
| `submitting`, `uncertain` | the node may or may not have the job | no |
| `queued`, `running` | the node has the job | no |
| `cancel_requested` | a stop is waiting for the node's confirmation | no |
| `unreachable` | the node stopped answering; nothing is known about the job | no |
| `succeeded`, `failed`, `cancelled` | the node's own answer | yes |
| `lost` | its machine is gone, a long search never found it, or the node says so after a restart | yes |
| `launching` | read by two queries, written by no current code | no |
| `terminal`, `completed`, `aborted` | an older node's words, stored as reported when a stop comes too late | yes |

On the node itself `lost` is not final: after a restart the process may still be there.

## Closing a job

A job is open until the node answers for it or its machine is confirmed gone. Its run can be over
earlier: a watchdog or a newer turn ends the run at once. So the two are closed separately:

- A confirmed loss always closes the job, in each ledger that has it, and revokes its token with it. It changes
  the run only if that is still open, and the mission only if the run was its current one. (At
  startup Core also finishes a loss that an earlier process recorded only in part.)
- Every open job the node has accepted is watched until it is closed, also after a restart, when a
  newer turn has replaced it, and when its mission is over. Queued messages wait for all of a
  mission's jobs, so a job nobody watches would hold them forever.
- The watcher of a job that is no longer its mission's current one writes nothing to the transcript.

## Known gaps

Still spelled out by hand: `resume_remote_goal.sql`, two tests, three comparisons in Lean (`Store.lean`,
`RemoteFleetAndRelay.lean`, `RemoteDispatch.lean`), `scripts/ops/orb-monitor` and
`scripts/rolling_upgrade_nodes.py`. Nothing yet rejects a new handwritten list. Mission statuses are not covered.

A node that restarts reports the jobs it had as `lost` after trying to stop them. Core closes such a job
although a failed stop would leave it running.

Six queries let a mission start another job while the first is `unreachable`, although that job may
still be running (`allowsNewJobSql`, `allowsNewJobOrStoppingSql`). The constants keep this
behaviour. Changing it also needs a way out for a job whose machine never comes back, so it
is a separate change. A seventh query counts jobs an operator forced onto a node and has its own
name for the same states (`freesOperatorSlotSql`).

## What is proved and what is tested

Proved for the Core types: the lists of states are complete and without duplicates, names are
distinct, and a generated list names exactly the states its predicate accepts. For the node's type
only completeness is. The exact text of every
list is checked at build time. That the queries around the lists are right is only tested.
