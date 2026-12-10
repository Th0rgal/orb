# Pi Harness Integration (`pi`)

Pi (`@mariozechner/pi-coding-agent`) is Orb's FV-first coding harness successor to OpenCode, built around **"Lean Decides, Thin Shell Does"**:

- **Lean 4 owns all critical state & policy**:
  - `Orb.Kernel.PiRpcSession` / `Orb.Kernel.piRpcStep` (`lean/Orb/Kernel.lean`, proved in `lean/Orb/Spec.lean`): RPC session lifecycle, mutually exclusive immediate vs. queued `set_model`, `StickyFence` on `aborted`/`closed`, and RPC `id`-correlated rollback on `set_model` rejection.
  - `Orb.Kernel.PiMcpPolicyInput` / `Orb.Kernel.piMcpConfigGate` + `Orb.Kernel.piSessionRelPathSafe`: secrets never in `argv`, `0700` per-mission `PI_CODING_AGENT_DIR`, `0600` config files, confined `.jsonl` session paths (zero `..`), read-only/plan mutation blocking.
  - `OrbNode.PiRpc` (`sandboxed-node pi-rpc`): pure-Lean subprocess driver piloting `pi --mode rpc --session <mission.jsonl>` over strict LF-delimited JSONL (`stdin`/`stdout`), applying `piRpcStep`, and cleanly terminating the process group and any child `turbo-lean mcp` stdio process on exit/abort.
  - `OrbCore.Harness.stepPiJsonLine`: JSONL normalization into `AgentEvent` with strict `Thinking` vs. `TextDelta` separation, `toolCallId` correlation (including `sandboxed__*` and `turbo_lean__*`), and fail-closed `TurnResult(isError := true, ...)` on RPC/process errors.
- **Minimal Pi TypeScript extension (`lean/OrbCore/pi/orb-extension/index.ts`)**:
  - Zero domain state; bridges the two MCP servers into Pi's tool registry:
    1. `sandboxed` over **Streamable HTTP** (`SANDBOXED_MCP_URL` + `Authorization: Bearer $SANDBOXED_MCP_TOKEN`, tools prefixed `sandboxed__*`).
    2. `turbo-lean` over **stdio** (`turbo-lean mcp`, tools prefixed `turbo_lean__*`, auto-enabled when `turbo-lean` is available on `PATH`).
  - Enables Pi's built-in read-only search tools (`grep`, `find`, `ls`) alongside `read`/`bash`/`edit`/`write` (or read-only subset `read`/`grep`/`find`/`ls` in `/plan` or `readonly` mode).
  - Applies Orb policy guards: blocks mutating tools (`write`, `edit`, non-readonly `bash`) in `readonly`/`plan` mode, and guards raw `lake build` invocations in Lean workspaces unless `SANDBOXED_ALLOW_RAW_LAKE=1` is set (directing agents to `turbo-lean` / `turbo_lean__*` MCP tools).

## Retries and provider failures

Core owns transient retry for Pi missions. The proxy fails over inside the
routing chain before the first byte, and Core re-runs a failed turn with a
durable, visible continuation ([turn-level recovery](../INFERENCE_PROTOCOLS.md#turn-level-recovery)).
`sandboxed-node pi-rpc` therefore sends `{"type":"set_auto_retry","enabled":false}`
before the prompt: Pi's own retry would add a third, invisible retry loop and
hold the node slot through its backoff. A Pi that does not know the command
answers `success:false`, which the driver ignores. An `agent_end` with
`willRetry: true` (Pi continuing after context-overflow compaction) does not
end the turn; the driver waits for the final `agent_end`. If Pi exits before
it, the driver reports `Pi RPC process ended before agent_end`
(`Orb.Kernel.piRpcEndedBeforeAgentEnd`), which Core classifies as
`harness_exited` and retries.

A final assistant message with `stopReason: "length"` and no visible text fails with
`pi_output_limit`. This includes a tools-and-reasoning turn that exhausts the model's
token budget after compaction. Completed tool calls remain in the transcript. Core
does not repeat them automatically. If the model supplied partial text, Orb displays it.

## Skills & Context Parity

- `OrbCore.Skills.nativeDirectory "pi"` maps to `.pi/skills`.
- Pi natively discovers `.pi/skills/<name>/SKILL.md`, `.agents/skills/<name>/SKILL.md`, `AGENTS.md`, and `CLAUDE.md`, and expands `/skill:<name>` commands directly in RPC mode.
- OrbCore's `remoteInstallPrelude` stages all delivered Library + project-context skills (including companion `references/**` files) into `.pi/skills/<name>/` before launching `pi`.

## Full-Catalog `models.json` & Mid-Session Model Switching

Node turns, Core-host turns and `orb-locald` turns on Core accounts all get this file from one
implementation, `OrbBin.HarnessProxy.piModelsJson`. Node turns stage it through the remote
prelude; Core-host and locald turns get `PI_CODING_AGENT_DIR=<state>/pi-home/<mission>` from
`harnessProxySetupWithHome`. Before 30 Nov 2026 a Core-host Pi turn had no such directory and
exited 1 with `Model "orb/…" not found`.

For every remote or proxied Pi mission, OrbCore stages a per-mission `PI_CODING_AGENT_DIR` (`0700`) containing:

- `models.json` (`0600`): registers provider `"orb"` (`api: "openai-completions"`, `baseUrl: "{proxyBase}/v1"`, `apiKey: "!printenv SANDBOXED_PROXY_API_KEY"`, `authHeader: true`) listing **the entire Orb Core routable model catalog** (all routing chains `builtin/*` + curated provider models + user-configured models), not only the initial model.
  - Pi runs the `apiKey` command, which prints `SANDBOXED_PROXY_API_KEY` from Pi's own environment, so no secret token is written to `argv` or stored in plaintext in `models.json`. A `!command` is the one form both Pi 0.73 (bare value = env var name) and Pi 1.7 (bare value = literal, `$NAME` = env var) resolve the same way; a bare name made Pi 1.7 send the literal string and get `401 unauthorized_proxy`.
  - Because every routable Orb model is registered in `models.json`, mid-session model switching (`PATCH /api/control/missions/:id/settings` with `model_override` / `model_effort`, or RPC `{"type":"set_model","provider":"orb","modelId":"..."}`) works cleanly against the exact same persistent JSONL session file (`--session <mission_dir>/session.jsonl`).
- `extensions/orb-extension/index.ts` (linked/staged from `lean/OrbCore/pi/orb-extension/index.ts` or passed via `--extension`).

## Fleet Topology & Verification (`turbo-lean mcp` + `pi`)

### Live verification receipt — `uruk` (2026-11-27)

| Component | Host | Status (`evidence tier`) | Observed details |
| --- | --- | --- | --- |
| `turbo-lean` | `uruk` | Verified (`executable-reproduced`) | `/usr/local/bin/turbo-lean` (`turbo-lean 0.1.0`) |
| `turbo-lean mcp` | `uruk` | Verified (`executable-reproduced`) | JSON-RPC 2.0 `initialize` → `turbo-lean-mcp 0.5.0`; `tools/list` returns 6 tools: `turbo_agent_step`, `turbo_check_decl`, `turbo_fast_check`, `turbo_audit_spec`, `turbo_pr_verify`, `turbo_cluster_status` |
| Node / Bun runtime | `uruk` | Verified (`executable-reproduced`) | `node v22.21.0`, `npm 10.9.4`, `bun 1.3.5` |
| `pi` (`@mariozechner/pi-coding-agent`) | `uruk` | Not yet globally installed in `/usr/local/bin/pi`; npm package `0.73.1` verified (`executable-reproduced`) | Tested locally in isolated npm install (`pi --version` → `0.73.1`, `--mode rpc`, `--session`, `--extension`, `--model`, `--thinking`, `PI_CODING_AGENT_DIR`) |
| `ashur`, `dgx-spark` | fleet | Pending operator rollout (`blocked`: coding-only mission has no fleet SSH keys) | Installed by the node's AutoUpdate from Core's CLI bundle (pi 1.7.0, [FLEET_HARNESSES.md](../FLEET_HARNESSES.md)); verify the `turbo-lean mcp` handshake below |

### Fleet rollout & verification commands (`uruk`, `ashur`, `dgx-spark`)

1. **`pi` comes from the node's AutoUpdate.** Core's CLI bundle pins Pi (1.7.0, the official
   `earendil-works/pi` release with its sha256). Each node installs it into
   `/opt/sandboxed-tools/pi/<version>/` as its own user when idle; see
   [FLEET_HARNESSES.md](../FLEET_HARNESSES.md). If a node reports `pi is not installed on this
   node` (exit 127), check that it appears in Core's `node_update_status.json` with the current
   `cli_bundle_version`. The root `update-node-harnesses --only pi` route is retired; it left
   root-owned directories that blocked AutoUpdate.

2. **Pi extension:** Core stages its embedded bridge on every remote turn, including resumed
   sessions. Set `ORB_PI_EXTENSION_PATH` to an explicit file to override the bundled version.

3. **Verify `turbo-lean mcp` JSON-RPC handshake on each build/FV node (`uruk`, `ashur`, `dgx-spark`):**
   ```bash
   printf '%s\n%s\n%s\n' \
     '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"orb-probe","version":"0.1.0"}}}' \
     '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
     '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
     | timeout 10 turbo-lean mcp
   ```
   Confirm `serverInfo.name == "turbo-lean-mcp"` and all 6 tools are returned.

4. **Build resource discipline when updating `turbo-lean` on any fleet host:**
   - Check active builds first: `pgrep -lx "lean|lake|turbo-lean"`.
   - Run one heavy build at a time with bounded parallelism (`--jobs 2`, `--max-memory-mb 6144`).

## Formal Specification & Audit

- Kernel definitions: `lean/Orb/Kernel.lean` (`PiRpcPhase`, `PiRpcSession`, `PiRpcEvent`, `PiRpcOutcome`, `piRpcStep`, `PiMcpPolicyInput`, `piMcpConfigGate`, `piSessionRelPathSafe`).
- Formal proofs & two-sided regressions: `lean/Orb/Spec.lean`.
- Human Spec Card: [`docs/spec-cards/pi-harness.md`](../spec-cards/pi-harness.md).
- Audit command: `turbo-lean --json audit-spec lean/Orb/Spec.lean`.

Pi passes at most 16 KiB of text from each bridged MCP result to the next model turn.
Oversized results include a truncation notice, and their full payload is omitted from Pi's
session details. This also applies when the visible text is small but the structured details
are large. Routine `list_privileged_access` calls return the caller's requests and grants.
Administrators can request a bounded audit with `audit_limit` (up to 50 entries per list).
