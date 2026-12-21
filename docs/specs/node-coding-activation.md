# Worker coding identity activation

A managed coding profile belongs to its enrolled service UID. A job may
change HOME, reset its shell environment, or use a direct harness launcher.
None of those choices should determine the managed profile path.

For both queued and forced starts, `PendingAsyncLaunch.prepare` carries the
ledger's writer flag and the resolved caller role. `allowCodingActivation`
in `lean/OrbNode/OrbNode/Runner.lean` limits the fallback to an admin writer on
a shared static worker, for a long-running raw command carrying the matching
Core mission identifier. This identifier describes the command shape and
does not confer authority. Build jobs, managed sandboxes, per-user execution,
members and read-only launches receive no new activation from this path.

If the worker account has no private coding-only enrollment, retain the
original command. Otherwise `bindCodingActivation` runs after shell startup.
A matching activated profile survives unchanged. If login activation was
missing, source the enrolled hook once before executing the original command.
A failed activation stops this launch with exit 78. No network operation,
secret value or private key is added to the job arguments or ledger.
The existing host login hooks and shared-UID trust model remain unchanged.
This fallback does not isolate processes that already share a Unix account.

`testCodingActivation` in OrbNode.SelfTest exercises the negative gates and
runs a cleared shell with a synthetic hook, a substituted HOME and an
untrusted profile hint. A non-login child must inherit the activated identity
without a second activation or trace disclosure. A broken hook must prevent
the harness from running.
