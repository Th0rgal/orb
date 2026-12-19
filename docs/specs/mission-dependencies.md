# Mission dependency wakeups

A mission can defer a specific follow-up until another mission settles, a
GitHub PR merges, or an Actions run succeeds. The existing `schedule_wakeup`
tool accepts a `dependency` in place of a timer. Each watch is one-shot. The
agent keeps working on independent tasks unless the user asked it to wait.
A watch never pauses the mission, grants repository access, merges a PR or
authorizes a deployment.

- `{"kind":"mission","mission_id":"…"}` watches a direct child in the same
  account. An attached child also notifies its parent by default unless
  `notify_parent:false` was explicit. A child awaiting input, blocked,
  interrupted, gone or terminal warrants inspection. Its status alone cannot
  prove success. Re-arm after unblocking if another callback is needed.
- `{"kind":"pr","repository":"org/name","number":42}` watches the exact PR.
  An open PR keeps waiting. A closed unmerged PR wakes the owner with a
  blocker notice and suppresses the deferred instruction.
- `{"kind":"ci","repository":"org/name","number":12345}` watches an Actions
  run ID, never a branch's latest run. A completed unsuccessful run wakes
  the owner with a blocker notice. A successful run only attests that run.
  Check the current head and required checks separately before merging.

GitHub watches are limited to unshared missions of enabled server owners.
Core makes bounded GET requests only to the GitHub API using the server
integration when available. It follows no redirects. A missing credential,
denied request, malformed response or wrong identity never proves success.
No external response text goes into a prompt, event or receipt. Stop, cancel
and replacement revoke the exact pending occurrence. A late poll cannot
overwrite a newer generation or request. Only the normal continuation
scheduler or local client can claim a ready watch. No polling runs under
the scheduler or SQLite transaction lock.

Each GitHub watch requires a nonblank request key and retains the registering
administrator's identity. Sharing or transferring the mission retires pending
and ready watches. Polling, listing and claiming require that same enabled
administrator to own an unshared mission. Legacy watches without a binding
cannot run. Replacing a ready watch for the same target starts a fresh poll.

The regression covers an independent timer and a dependency on the same
mission, a blocked child, pending and failed checks, identity mismatches,
and cancellation during an in-flight poll. A poll deadline never means the
dependency is satisfied. See [continuation delivery](../SCHEDULED_CONTINUATIONS.md).
