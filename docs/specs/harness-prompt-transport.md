# Harness prompt transport

A turn prompt never becomes an exec argument. Linux refuses any single
argument or environment string longer than 128 KiB (`MAX_ARG_STRLEN`) with
`E2BIG` ("Argument list too long"), and a prompt with a pasted log, a
continuation or a history handoff can be larger.

On 30 Nov 2026 a remote Antigravity turn on babylon exited 126 with
`agy: Argument list too long`: Core read the staged prompt back from fd 3 into
a shell variable and passed it as `agy --print="$agy_prompt"`. The fd 3
staging was correct (see [remote-skill-bundle-transport.md](remote-skill-bundle-transport.md),
the same mechanism that fixed the 15 Nov skill-bundle outage, #1812); the last
hop put the prompt back into argv.

## Remote turns (`OrbCore/RemoteDispatch.lean`)

`stagePromptOnFd3` carries the prompt in UTF-8-safe environment chunks of at
most 96 KiB, writes them to a private `mktemp` file, opens it on fd 3 and
unlinks it. Every harness then reads fd 3 as its stdin:

| Harness | Command tail |
| --- | --- |
| Claude Code | `claude -p … <&3` |
| Codex | `codex exec … -` (or `resume <id> -`) `<&3` |
| OpenCode | `sandboxed-node opencode-acp …` or `opencode run …` (no message argument) `<&3` |
| Pi | `sandboxed-node pi-rpc …` or `pi --mode json -p …` (no message argument) `<&3` |
| Antigravity | `agy <options> <&3` (a piped prompt runs in print mode; remote turns always pass `--disable-slash-commands` since Core drives remote Goals) |
| Grok | `grok … --prompt-file /dev/stdin <&3` |

Nothing in the command may expand the prompt (`"$(cat <&3)"`, a shell
variable) into an argument.

## Local turns (`OrbBin/ClaudeControl.lean`)

Turns that `orb-locald` and Core launch on their own host build their CLI with
`buildOneShotHarnessInvocation`, which returns the arguments and, separately,
the prompt to deliver on stdin. `startHarnessTurn` writes that prompt to a
`0600` `mkstemp` file; the launch shell opens it as stdin and unlinks it before
it starts the harness (both the file-spooled and the direct launch path). The
file is removed if the spawn fails.

Codex reads `-`, OpenCode and Pi read a piped message, Antigravity runs a piped
prompt in print mode (`--disable-slash-commands` is passed whenever the prompt
is not a canonical `/goal <objective>` turn so mid-sentence `/goal` mentions in
prose never arm `agy`'s internal Goal stop-hook) and Grok reads
`--prompt-file /dev/stdin`. Claude Code and
OpenCode ACP turns already send the prompt over their stdio protocol. Vibe is
the exception: `vibe -p` reopens `/dev/tty` after reading stdin, which a
headless run does not have, so a custom or Vibe one-shot CLI still takes
`--prompt <text>`; Vibe normally runs through `vibe-acp`.

The Antigravity-local launcher on a Core grant (`antigravity_native_launch.py`)
`execvp`s `agy`, so stdin passes through it unchanged.

## Tests

- `orb-core-test` (`StreamableMcpTests`): for every remote harness, a prompt
  larger than 256 KiB keeps the command under 64 KiB and every environment
  entry under 128 KiB, and running the real command under `bash -c` against stub
  CLIs delivers the exact prompt on stdin with under 8 KiB of arguments.
- `orb-bin-test`: `buildOneShotHarnessInvocation` keeps a >256 KiB prompt out
  of the arguments for Codex, OpenCode, Antigravity, Grok and Pi, and
  `startHarnessTurn` delivers it to a stub `agy` on stdin through both launch
  paths.
