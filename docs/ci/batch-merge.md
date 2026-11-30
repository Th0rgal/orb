# Batch merge: test several PRs once

GitHub's merge queue is only available to organization-owned repositories, and
`Th0rgal/orb` is owned by a user. `scripts/batch_merge.py` gives the same result
by hand: the PRs are tested once as their merged result, and master receives one
commit per PR.

## When

Several PRs are ready (reviewed, green on their own) and would otherwise land
one after another, each push to master cancelling the previous master run and
each deploy waiting for its own CI. On 30 Nov five PRs took hours this way.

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

When every check on the batch PR is green:

```bash
python3 scripts/batch_merge.py land <batch-pr>
```

This rebase-merges the batch PR (only if its head is still the tested commit),
so master gets the per-PR commits. If master did not move since `prepare`, the
resulting master tree is exactly the tested tree: the master push reuses the
batch PR's verification receipt and `orb-deploy master` installs the batch PR's
binaries without building. It then closes each member PR with a comment naming
its commit on master. If master moved, the rebase produces a new tree, which the
master push tests as usual before deploy.

Never squash-merge the batch PR: that folds the member PRs into one commit.
