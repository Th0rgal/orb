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
| `lost` | the node or its machine is gone, and the job with it | yes |
| `terminal`, `completed`, `aborted` | written by older builds | yes |

On the node itself `lost` is not final: after a restart the process may still be there.

## Known gap

Six queries let a mission start another job while the first is `unreachable`, although that job may
still be running (`allowsNewJobSql`, `allowsNewJobOrStoppingSql`). The constants keep this
behaviour. Changing it also needs a way out for a job whose machine never comes back, so it
is a separate change.

## What is proved and what is tested

Proved: the lists of states are complete and without duplicates, names are distinct, and a
generated list names exactly the states its predicate accepts. The exact SQL text is checked at
build time. That the queries around the lists are right is only tested.
