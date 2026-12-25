# Orb side agents (`/btw`)

`/btw` opens an independent agent conversation in the side panel. Settings → Btw
selects its harness and model. The default harness is Pi. Until the user saves a
model, a Pi `/btw` runs `google-ai-ultra/gemini-4-carbon` while the pickers'
catalog (`/api/providers/backend-models`) lists it, that is while an account the
user's turns may borrow has a usable Google AI Ultra plan sign-in for Pi (its own
quota), and `builtin/smart` otherwise. One rule per client: desktop
`btwDefaultModel` (`orb/src/sideQuestionStorage.ts`), Android
`OrbSideAgent.defaultModel`. A plan turn that fails falls back through the usual
plan refusal and account switch.
Settings apply to the next question. Changing the harness, model, or source
placement creates a fresh agent session with the previous side conversation as
context.
placement creates a fresh agent session with a new context cursor.

The agent runs on the source mission's host and in its working directory. It
has the harness's normal tools and permissions, with no extra Orb tool filter
or token budget. Files are shared: edits are immediately visible to the main
agent. Side questions do not enter the main agent's prompt or stop its run.

Every `/btw` prompt tells the agent to call MCP `get_capabilities` first for
configuration facts (models, accounts, machines, limits) and to prefer live tools
over Hindsight memory and skills for current configuration. `get_capabilities`
returns the caller's picker catalog per harness with each provider account's live
status (`models`), and the managed compute catalog with the per-turn memory cap
on a managed VM (`compute`). A side question runs read-only; a read-only Pi keeps
the read tools of Orb's MCP (`READONLY_SANDBOXED_TOOLS` in
`lean/OrbCore/pi/orb-extension/index.ts`), and Core refuses every mutating tool to it anyway.
When a request needs more, the agent calls `request_full_access` and the user approves
with a fingerprint: see [specs/btw-full-access.md](specs/btw-full-access.md).

A Pi side conversation keeps its context across follow-ups: on a fleet node every
turn resumes the mission's `sessions/mission.jsonl`; on Core's host and through
`orb-locald` with Core accounts, the first turn opens
`$PI_CODING_AGENT_DIR/sessions/mission.jsonl` and later turns resume that path.

Each turn includes the recorded main conversation, the current visible
transcript, and side conversation history. This is historical context, not a
live subscription while the side agent is answering. Attachments are uploaded
to the target host and their paths passed to the agent; local images also use
native harness attachment arguments.
The first turn includes a bounded recent excerpt. Subsequent turns include only
public events after the session's last accepted cursor (at most about 6.5 KiB
of automatic excerpts), plus a short live-text snapshot only when it changed.
Legacy sessions without a cursor are migrated to a fresh child; their saved side
history is linked from the archive instead of replayed into the prompt.
The child harness already retains its own side history; Orb does not reinsert
that history into every prompt. The cursor advances only after launch/message
acceptance and resets for a different child/model/placement or reset event log.

`@conversation` points to `.paloma/conversation/<snapshot-id>/conversation.json`
inside the actual harness workspace (including a transferred workspace). It lists ordered `transcript.md` and `events.jsonl` parts containing the
full available public history and tool arguments/results. Archives omit private
thinking and unsent drafts. Large archives are split into bounded uploads, not
silently truncated. Agents are instructed to search/read relevant passages.
Uploads are staged into that workspace before the side harness starts, without
changing harness permissions. Core stages host snapshots through the authenticated
`/btw/context` endpoint; remote job startup copies the verified upload paths; local
Orb writes through its native workspace adapter. Paths reject traversal and
symlinks. Immutable snapshot paths avoid cross-conversation overwrite races. Each
send refreshes the archive; it is a snapshot, not a live subscription during the
answer. Files are staged through the existing local/Core/node upload transport.
This reduces prompt tokens, not archive upload bandwidth or retained harness
context. Reading the entire archive can still consume substantial tokens.

The launch request sets `side_context_mode: "incremental"` so Core does not
prepend the parent history a second time. Legacy callers retain their existing
snapshot behavior, capped to the first 4 KiB and latest 20 KiB of serialized
history when it exceeds 24 KiB. The prompt explicitly marks omitted context;
the current question is preserved. This prevents long-running parent sessions
from exceeding the remote process argument limit. Attachments are uploaded to the target host and their paths
passed to the agent; local images also use native harness attachment arguments.

Core creates the side mission through `POST /api/control/missions/:id/btw/agent`.
Only that internal launch path permits the source workspace to remain occupied and mints the reserved `btw-parent:<id>` tag.
Side missions carry `btw-parent:<id>` — and workers they launch carry `btw-subagent` in addition to `parent_mission_id` — so the entire `/btw` subtree is excluded from Orb's conversation lists, project folders, Inbox, conversation search, and global archives on desktop, iOS, and Android. They remain accessible by ID for the side panel's transcript and lifecycle operations. Because `btw-parent:<id>` is minted only by Core, the side session is authorized by default (without an extra approval prompt) to read and control its associated parent conversation across its `fork-of:` lineage chain (`get_mission`, `get_mission_events`, `get_mission_diagnostics`, `list_mission_files`, `read_mission_file`, `send_message_to_mission`, `answer_mission_question`, `cancel_mission`, `resume_mission`, `ask_mission`); the prompt instructs the side agent not to message or stop the main agent unless the user asks it to, and arbitrary unrelated missions still require `request_mission_access`. Reconnecting to an already-running side session (`409` on launch) attaches the `/btw` panel to that session in place and never opens it as a standalone conversation. Archive pagination counts raw rows before filtering, so hidden sessions cannot skip subsequent pages.
Local runs use the ordinary client-run protocol with a distinct run and harness
session identity. Remote runs use the regular mission runner.

The panel stores its conversation and child mission identity in connection-scoped
local storage and reconciles history and active runs across the parent's `fork-of:`
chain from Core (`btw-parent:<id>`). Reloading or switching conversations reconnects
to an active Core side session without interrupting it, caches finished side threads
by `(activity, status)`, and retries transient poll errors while watching; see
[`docs/specs/side-questions.md`](specs/side-questions.md) for the state and
reconciliation invariants. Closing the panel hides it; Stop cancels only the side agent. Follow-up questions
submitted while a side turn is running enter the same durable server-backed queue
(`POST /api/control/message` with `queue_followup: true`, or the local queue
worker for client-placed local runs) as the main conversation, with `Edit`,
`Send now` (interrupt and promote), and `Remove` across desktop, iOS, and Android.
`.btw-thread` uses the shared `createPinnedScroll` owner
(`overflow-anchor: none` + `scrollKeeper` during panel divider drags and dock
height changes) and `.btw-composer-dock` uses the shared `floatingDock` observer
to publish `--btw-dock-height` from `ResizeObserverEntry.borderBoxSize` without
applying `--btw-dock-height` back as `min-height` on the dock itself — so
expanding and shrinking the composer, draining queued follow-ups, hiding/re-showing
the sidebar, or resizing the divider keeps the bottom fade mask aligned with the
live composer height and never cuts the thread above a single-line input. Local
execution still requires the owning Orb process/computer.

Verification: frontend unit tests cover separate child creation, continuation,
local placement, and cancellation; WebKit tests cover panel persistence and
attachments. The opt-in `btw_same_workspace_roundtrip` native test launches real
OpenCode through Core's client-run protocol, reads a fixture using tools, and
checks the working directory and captured session identity.
