# When a machine counts as online

The apps offer only machines that Core reports as `online`, so a wrong "offline" stops the user from
starting a mission there.

## Rules

1. A machine is online while its last successful answer is at most 90 seconds old. This holds for rented
   machines (relay poll) and for fixed ones (heartbeat). One slow or lost answer changes nothing.
2. The fleet view waits at most 2.5 seconds for all heartbeats. A machine that answers later keeps its last
   known size, its live figures are unknown (`capacity_cached`), and `error` says what happened.
3. A machine that answers with an error is `degraded` at once.
4. A heartbeat does only work that takes milliseconds. Anything that starts a program, such as asking
   each CLI for its version, runs in the background and the heartbeat reports the last result.

A machine that really stops is therefore shown as online for up to 90 seconds. A mission started in
that time fails with the connection error, as it would right after any check.

What is proved: nothing. Both rules are tested (`NodeLivenessTests.lean`, `AutoUpdateTests.lean`).
