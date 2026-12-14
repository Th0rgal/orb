# Batch merge: test several PRs once

GitHub's merge queue is only available to organization-owned repositories, and
`Th0rgal/orb` is owned by a user. `scripts/batch_merge.py` gives the same result
by hand: the PRs are tested once as their merged result, and master receives one
commit per PR.

## When

Several PRs are ready (reviewed, green on their own) and would otherwise land
one after another, each push to master cancelling the previous master run and
each deploy waiting for its own CI. On 30 Nov five PRs took hours this way.

## Moving a stacked PR to master

Keep a dependent PR in draft while its parent lands. Rebase the child onto
the landed tree, verify the diff, change its base to master and then mark
it ready for review. The order matters. Editing the base alone triggers
triage, but neither CI nor Nix subscribes to the edited event. A green
triage result can therefore coexist with a missing CI OK.

Before including the PR, verify that the CI workflow ran for this PR and
head against the current master. Check the merge candidate again after a
base change. If a ready PR was already retargeted and has no such run,
confirm that no matching run is queued or active. With auto-merge off,
the PR owner can return it to draft and mark it ready again. Wait for the
ready run to pass, including Plan and CI OK. A cancelled draft run or an
older green run on the parent branch cannot supply that evidence.

## Procedure

```bash
python3 scripts/batch_merge.py prepare 2354 2355 2358
```

This branches `batch/<timestamp>` from `origin/master`, squash-applies each PR
in the given order as one commit titled `<PR title> (#N)` (what GitHub's squash
merge writes), pushes it and opens a `Batch: #2354 #2355 #2358` PR. A PR that
does not apply cleanly stops the batch: rebase it, or land it alone.

CI runs once on the batch PR and, as for any PR from this repository, publishes
the binaries it tested for the combined tree (`orb-release-x86_64-<tree>`, see
[build-once.md](build-once.md)).

Wait for CI OK and all blocking checks on the batch. The CLI reports pending
or failed Orb performance and Android lint advisory jobs without delaying the
merge. Only the two exact job names in the CI workflow qualify. Unknown jobs,
the release APK check and the ordinary performance job still block on failure.
The tool checks that the CI OK run belongs to the CI workflow file, the
batch PR and its current head. Outstanding batch and member reviews block
landing. The person landing the batch follows up on any failed advisory.

To land the reviewed batch, run

```bash
python3 scripts/batch_merge.py land <batch-pr>
```

Each prepared commit records the member number and full head revision in an
`Orb-Member` trailer. Landing requires a successful CI OK and recomputes each
tree against current master in order. A moved base, changed member, missing
receipt or unexpected tree requires a fresh batch. Recheck reviews before
landing. GitHub protects the batch head at merge time but cannot atomically
lock the member branches.

After rebase merge the script compares each landed tree with its tested tree
before closing any members. It leaves changed branches open for review.
If verification fails after merge, inspect master before retrying or closing
any PRs. Exact trees allow the release pipeline to reuse tested binaries.

Never squash-merge the batch PR: that folds the member PRs into one commit.
