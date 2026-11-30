# Spec Card: OpenCode ACP Goal Continuation & CLI Prompt Framing (`OrbBin.AcpGoal` / `OrbBin.Spec` / `OrbBin.ClaudeControl`)

- **Repository & sync commit:** `Th0rgal/orb@21c9c7c46e2443d5bef4226e8e4f74492e3fe603` (branch `feat/spec-w2-c3-acp-goal-and-framing`, Category C3: `#2286`, `#1981`)
- **Covered files:**
  - `lean/OrbBin/OrbBin/AcpGoal.lean` (`acpGoalCompletionMarker`, `parseGoalPrompt?`, `hasAcpGoalCompletionMarker`, `formatAcpGoalPrompt`, `AcpGoalDecision`, `acpGoalEmptyOutputError`, `stepAcpGoalRound`, `bindFlagPromptArg`)
  - `lean/OrbBin/OrbBin/Spec.lean` (§7: `acp_wire_prompt_never_raw_goal`, `acp_goal_fails_closed_on_empty`, `acp_goal_terminates_at_budget`, `acp_goal_stops_on_marker`, `acp_goal_stops_on_stopping_or_cancelled`, `acp_goal_continues_under_budget`, `acp_goal_continue_prompt_never_raw_goal`, `parseGoalPrompt?_*`, `acp_round0_*`, `bindFlagPromptArg_*`, `AcpGoalContract`, `PromptBindContract`, derived corollaries, two-sided regression theorems & mutants)
  - `lean/OrbBin/OrbBin/ClaudeControl.lean` (`buildOneShotHarnessInvocation`, `driveOpenCodeAcpTurn`, `startHarnessTurn`)
  - `lean/OrbBin/OrbBin/SelfTest.lean` (`runOpenCodeAcpTests`, `runAllTests`)
- **Intent & violation harm (1 sentence):** Ensure OpenCode ACP `/goal` sessions never forward raw `/goal` on the ACP wire (which triggers silent empty `end_turn`, `#2286`), never spin in infinite empty-turn, stuck-round, or unbounded continuation loops, always continue active under-budget rounds, and never pass flag-shaped prompts (`-v`, `--help`, `--model ...`) as bare CLI options (`#1981`).

## Requirement Mapping

| Req | Domain requirement | Formal declaration / theorem | Location |
| --- | --- | --- | --- |
| `R1` | ACP wire prompt for any objective and round never starts with `"/goal"` (`#2286`) | `acp_wire_prompt_never_raw_goal`, `acp_goal_continue_prompt_never_raw_goal`, `acp_goal_contract_forbids_raw_goal` | `lean/OrbBin/OrbBin/Spec.lean:1049`, `1147`, `1539` |
| `R1b` | `/goal` prefix parsing (`"/goal"` -> `some ""`, `"/goal " ++ obj` -> `some obj.trimAscii.toString`, `"/goals" ++ rest` -> `none`) and round-0 wire selection never forward raw `"/goal"` for non-empty objectives | `parseGoalPrompt?_bare`, `parseGoalPrompt?_with_space`, `parseGoalPrompt?_rejects_goals`, `acp_round0_wire_selection_never_raw_goal`, `acp_round0_space_goal_never_raw_goal` | `lean/OrbBin/OrbBin/Spec.lean:1327`, `1337`, `1426`, `1465`, `1481` |
| `R2` | Silent empty round (`!stopping`, `stopReason ≠ "cancelled"`, empty trimmed text, `!roundHadActivity` i.e. zero tool activity) fails closed instead of looping | `acp_goal_fails_closed_on_empty`, `acp_goal_contract_forbids_empty_loop` | `lean/OrbBin/OrbBin/Spec.lean:1068`, `1566` |
| `R3` | Continuation budget cap (`round + 1 ≥ maxRounds`) never emits `.continueNext` (derived corollary from `nr = r + 1 ∧ nr < m` in `AcpGoalContract`) | `acp_goal_terminates_at_budget`, `acp_goal_contract_forbids_budget_overrun` | `lean/OrbBin/OrbBin/Spec.lean:1085`, `1627` |
| `R4` | Standalone completion marker outside CommonMark §4.5 code fences (`≤ 3` leading spaces, no `` ` `` in backtick fence info string) finishes cleanly (`.finishOk`) | `acp_goal_stops_on_marker`, `hasAcpGoalCompletionMarker` | `lean/OrbBin/OrbBin/Spec.lean:1103`, `lean/OrbBin/OrbBin/AcpGoal.lean:32` |
| `R5` | User stop (`stopping = true`) or ACP `"cancelled"` stopReason finishes cleanly (`.finishOk`) | `acp_goal_stops_on_stopping_or_cancelled` | `lean/OrbBin/OrbBin/Spec.lean:1116` |
| `R6` | Active non-empty round below budget continues monotonically (`nr = r + 1`, `nreq = 100 + nr`, `nr < m`, `np = formatFn obj (r + 1)`, `¬ np.startsWith "/goal"`) | `acp_goal_continues_under_budget`, `AcpGoalContract`, `acp_goal_contract_forbids_stuck_round`, `acp_goal_contract_forbids_never_continue`, `stepAcpGoalRound` | `lean/OrbBin/OrbBin/Spec.lean:1128`, `1497`, `1687`, `1734`, `lean/OrbBin/OrbBin/AcpGoal.lean:86` |
| `R7` | Typed CLI prompt binding partitioned into 3 mutually exclusive flag shapes (`endsWith '='`, `""`, other non-empty) with bare-prompt exclusion (`≠ #[prompt]`) derived as a corollary (`#1981`) | `bindFlagPromptArg_never_bare_prompt`, `bindFlagPromptArg_antigravity_inline`, `bindFlagPromptArg_empty_uses_separator`, `bindFlagPromptArg_flag_pair`, `PromptBindContract`, `prompt_bind_contract_never_bare_prompt`, `prompt_bind_contract_forbids_bare_flag_prompt`, `prompt_bind_contract_forbids_agy_split_flag` | `lean/OrbBin/OrbBin/Spec.lean:1171-1222`, `1778`, `1798`, `1834`, `1870` |
| `R8` | Production driver executes the proved pure functions directly (single definition) | `ClaudeControl.driveOpenCodeAcpTurn` -> `stepAcpGoalRound`, `ClaudeControl.buildOneShotHarnessInvocation` -> `bindFlagPromptArg` (Vibe and custom CLIs) | `lean/OrbBin/OrbBin/ClaudeControl.lean:1739-1788`, `2344`, `2435` |

## Reachable Positive Trace

1. User submits `"/goal Ship the fix"` to `startHarnessTurn` on `opencode`.
   - `parseGoalPrompt? "/goal Ship the fix"` -> `some "Ship the fix"` (`parseGoalPrompt?_with_space`, `SelfTest.lean:1058`).
   - Initial wire prompt: `formatAcpGoalPrompt "Ship the fix" 0` -> `"[Goal mode]\nObjective: Ship the fix\n\n..."` (does not start with `"/goal"`, `acp_round0_space_goal_never_raw_goal`).
2. Round 0 completes with `stopReason = "end_turn"`, `roundText = "Working on step 1."`, `roundHadActivity = false`, `stopping = false`, `maxRounds = 5`.
   - `stepAcpGoalRound "Ship the fix" 0 5 false "end_turn" "Working on step 1." false` -> `.continueNext 1 101 (formatAcpGoalPrompt "Ship the fix" 1)` (`acp_goal_continues_under_budget`, `SelfTest.lean:1096`).
3. Round 1 completes with `roundText = "Finished!\n<!-- GOAL_COMPLETE -->"`.
   - `hasAcpGoalCompletionMarker roundText = true` -> `stepAcpGoalRound ...` -> `.finishOk` (`acp_goal_stops_on_marker`, `SelfTest.lean:1092`, live mock ACP test in `SelfTest.lean:1148-1160`).
4. Flag-shaped prompt `"--model is part of this prompt\nwith 'quotes' and a trailing newline\n"` passed to `buildOneShotHarnessInvocation "antigravity" ...`:
   - The prompt is delivered verbatim on stdin (`stdinPrompt?`) and never becomes an argument, so it cannot be parsed as a flag or exceed the 128 KiB exec argument limit (`docs/specs/harness-prompt-transport.md`). `bindFlagPromptArg` still frames the prompt for Vibe and custom CLIs, the only one-shot harnesses that take it as an argument.

## Epistemic Boundary

- **Proved (`kernel-checked`, `0 import Lean`, `0 sorryAx`, `0 native_decide`, axioms strictly `[propext, Classical.choice, Quot.sound]`):**
  - `acp_wire_prompt_never_raw_goal`, `acp_goal_fails_closed_on_empty`, `acp_goal_terminates_at_budget`, `acp_goal_stops_on_marker`, `acp_goal_stops_on_stopping_or_cancelled`, `acp_goal_continues_under_budget`, `acp_goal_continue_prompt_never_raw_goal`.
  - `parseGoalPrompt?_bare`, `parseGoalPrompt?_with_space`, `parseGoalPrompt?_rejects_goals`, `acp_round0_wire_selection_never_raw_goal`, `acp_round0_space_goal_never_raw_goal`.
  - `bindFlagPromptArg_never_bare_prompt`, `bindFlagPromptArg_antigravity_inline`, `bindFlagPromptArg_empty_uses_separator`, `bindFlagPromptArg_flag_pair`.
  - Core contract satisfaction: `acp_goal_impl_satisfies_contract` (`AcpGoalContract formatAcpGoalPrompt stepAcpGoalRound`) and `bind_flag_prompt_satisfies_contract` (`PromptBindContract bindFlagPromptArg`).
  - Derived corollaries & deductive bug-class exclusion from the core contracts: `acp_goal_contract_forbids_raw_goal`, `acp_goal_contract_forbids_empty_loop`, `acp_goal_contract_forbids_budget_overrun`, `acp_goal_contract_forbids_stuck_round`, `acp_goal_contract_forbids_never_continue`, `prompt_bind_contract_never_bare_prompt`, `prompt_bind_contract_forbids_bare_flag_prompt`, `prompt_bind_contract_forbids_agy_split_flag`.
- **Counterexample / mutant-refuted (`kernel-checked`):**
  - `mutantFormatRawGoal` (forwards raw `"/goal " ++ objective` on round 0, reproducing `#2286`) -> hits `AcpRawGoalWireBug` (`mutant_raw_goal_hits_bug`) and fails `AcpGoalContract` (`mutant_raw_goal_rejected`).
  - `mutantStepOmitEmptyGuard` (inverts `!roundHadActivity` in the empty-output guard) -> hits `AcpEmptyOutputLoopBug` (`mutant_omit_empty_guard_hits_bug`) and fails `AcpGoalContract` (`mutant_omit_empty_guard_rejected`).
  - `mutantStepOmitBudgetCap` (uses off-by-one `round > maxRounds` instead of `round + 1 ≥ maxRounds`) -> hits `AcpBudgetOverrunBug` (`mutant_omit_budget_cap_hits_bug`) and fails `AcpGoalContract` (`mutant_omit_budget_cap_rejected`).
  - `mutantStuckRound` (resets `nr = 0` on continuation instead of incrementing `r + 1`) -> hits `AcpStuckRoundBug` (`mutant_stuck_round_hits_bug`) and fails `AcpGoalContract` (`mutant_stuck_round_rejected`).
  - `mutantNeverContinue` (always returns `.finishOk`, never continuing active under-budget rounds) -> hits `AcpNeverContinueBug` (`mutant_never_continue_hits_bug`) and fails `AcpGoalContract` (`mutant_never_continue_rejected`).
  - `mutantBindPromptBare` (omits `"--"` separator when flag is empty) -> hits `FlagPromptBareTokenBug` (`mutant_bare_prompt_hits_bug`) and fails `PromptBindContract` (`mutant_bare_prompt_rejected`).
  - `mutantBindAgySplitFlag` (splits `"--print="` into `#["--print", prompt]`, reproducing `#1981`) -> hits `AgySplitPrintFlagBug` (`mutant_agy_split_flag_hits_bug`) and fails `PromptBindContract` (`mutant_agy_split_flag_rejected`).
- **Executable-reproduced (`orb-bin-test`):**
  - Unit assertions covering `parseGoalPrompt?`, `hasAcpGoalCompletionMarker` (standalone, CRLF, fenced, 4-space-indented non-closer, 3-space-indented closer, column-0 inline backtick code span, mid-message), `formatAcpGoalPrompt`, all branches of `stepAcpGoalRound`, `bindFlagPromptArg`, and `buildOneShotHarnessInvocation "antigravity"` on flag-shaped multiline prompts (delivered on stdin).
  - End-to-end scripted mock `opencode acp` subprocess tests verifying multi-turn completion without raw `/goal`, empty-output fail-closed exit code `1`, and `maxGoalRounds` cap exit code `0`.
- **Unchecked (caller obligations & external CLI TCB):**
  - `hasAcpGoalCompletionMarker` fence-state accuracy over arbitrary Markdown documents is tested empirically (`SelfTest.lean`), not formally proved equivalent to the full CommonMark §4.5 grammar.
  - `driveOpenCodeAcpTurn` I/O loop: JSON-RPC line framing (`OrbBin.Json.parse`), `session/update` text and tool-activity extraction (`parseOpenCodeAcpUpdate`, `upd.activity?.isSome`), POSIX pipe reads/writes (`PosixExt`), and `sp.state` mutex observation (`stopping`) are outside the Lean kernel proof and form the runtime TCB feeding `stepAcpGoalRound`.
  - Downstream external CLI argument parsers (`agy`, `codex`, `opencode`, `grok`, `vibe`, `pi`) and POSIX `execve` / `/bin/sh` wrapper quoting are external TCB: the Lean proofs guarantee the `Array String` tokens produced by `bindFlagPromptArg`, not how each third-party CLI binary parses its own `argv` (e.g., how each CLI reads its stdin prompt in `buildOneShotHarnessInvocation`, and remote shell dispatch in `OrbCore/RemoteDispatch.lean` is outside this module's ownership).
  - Caller obligation in `startHarnessTurn` (`ClaudeControl.lean:2878-2881`): rejecting bare empty `/goal` (`parseGoalPrompt? trimmedPrompt == some ""`) before spawning ACP is checked at runtime (`source-derived`) and modeled in `acp_round0_wire_selection_never_raw_goal`, not forced by `stepAcpGoalRound`'s type.
- **Outside scope:**
  - Remote-node goal orchestration (`OrbCore.RemoteGoal`), `OrbLocald` RPC dispatch (`OrbLocald/Rpc.lean`), `opencode` internal TUI slash-command routing, LLM prompt-injection / model compliance with emitting `<!-- GOAL_COMPLETE -->`, and process-group reaping semantics.
