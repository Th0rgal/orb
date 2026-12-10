# Mission attachments

`start_mission` (and `consult_model`, which shares its code) takes
`attachments: [{kind: "file" | "folder", path}]`. Core copies each one from the
calling mission's workspace into the child's workspace at
`.paloma/attachments/<name>` before the child's first turn. `<name>` is the last
segment of the path. A folder keeps its tree under that name.

Code: `lean/OrbCore/OrbCore/MissionAttachments.lean` (Core) and
`OrbNode.Transfer.FilesRequest` / `operateTransfer` (`lean/OrbNode/OrbNode/Transfer.lean`, nodes).

## Incident (2026-12-10)

A parent mission on `dgx-spark` started a child on a managed Colab L4 VM. It
attached a 137 MB training-pack folder (about 12 files, three over 20 MiB) and then
two single files. The MCP gateway accepted `attachments` but never read them. The
child found no `.paloma/` at all, and the training could not run.

## Rules

**R1: Paths name the calling mission's workspace.** A path is relative to the
workspace of the mission that calls the tool, on whatever machine that workspace
lives: Core, a static node, or a managed VM. `parent_mission_id` does not change the
source, so a caller cannot read another mission's files. An absolute path is
accepted when it names that workspace through its recorded working directory or
through its folder `/<mission id>/` on a node. A caller with no mission, or one
placed on a desktop (`placement:client`), cannot attach anything.

**R2: Refused before anything exists.** These are refused with `attachment_refused`
before a VM is rented or a mission row is written:

- `..`, `.`, empty segments, backslashes, or an absolute path outside the workspace;
- a protected name in any segment (`OrbNode.Transfer.isProtectedSegment`: `.env`,
  keys, `.ssh`, credentials, harness configuration);
- kind `controller`. On the desktop `@controller` names the project controller, not a
  file, so there is nothing to copy. Read the board with `read_project_board`;
- other kinds, more than 64 attachments, or two attachments with the same name.

**R3: Copied before the child exists.** The copy runs after placement is decided and
before the mission row is inserted. The child is recorded on the concrete machine
that received the files, not on `auto` or a sandbox name. If anything fails, the
call returns `attachment_failed: <path or step>: <reason>`. Core then releases a
rented or reused VM, and no mission, job or turn exists. A fresh managed VM is
already ready at this point: the spawn waits for it (`bootstrapAndWait`).

**R4: One protocol for every placement.** The copy is the machine-transfer block
protocol, through `executeSideTransferOp` with `attachments: true`:

1. `snapshot` with `paths` on the caller's machine. Only those paths are walked
   and copied into `.transfers/<tid>/source`. Git-ignored and rebuildable files under
   them are included. Protected files and symlinks are left behind and reported in
   `attachments_skipped`. No Git bundle is made.
2. `stage` the renamed manifest on the child's machine.
3. `read` and `write` 1 MiB blocks, relayed by Core. Each request carries one block
   (about 1.4 MB of JSON), far below the node's 16 MiB request cap and the
   relay's limits.
4. `verify` the SHA-256 of every file, then `install` the files into
   `<workspace>/.paloma/attachments/`.
5. `discard` both transfer areas, also after a failure.

The node runs attachment operations beside the live parent. A whole-workspace move
is refused while the mission has live jobs, but an attachment copy reads only the
named paths and writes only into the transfer area and `.paloma/attachments`. The
node accepts only `snapshot` (with `paths`), `read`, `stage`, `write`, `verify`,
`install` and `discard` in that mode. `install`, `discard` and `paths` are refused
outside it, including through Core's client-facing machine-transfer API.

**R5: Retryable per block.** Every operation is idempotent. A snapshot or stage
returns what is already there, a block is written at a fixed offset, and `verify`
and `install` recheck what landed. An `install` that finds its own file in place
succeeds. It never overwrites a different file. An operation that cannot reach the
machine (a dropped relay or tunnel request, which Colab's tunnel does now and then)
is retried 4 times, 1 s, 2 s and 4 s apart. A refusal from the node is not retried.

**R6: Same node, same workspace.** A child that inherits its parent's node and
workspace (`fork-workspace:`) receives the copy in that shared workspace, as a copy
local to the node. A name already there with different content is refused.

**R7: Limits.** Up to 64 attachments, 10,000 files and 2 GiB in total. The child's
first prompt ends with a note listing what is in `.paloma/attachments/`. The tool
result lists `attachments: [{path, kind, destination, bytes, files, sha256 (file
only)}]` and, when something was left behind, `attachments_skipped: [{path, reason}]`.

## Known limits

- The copy is synchronous. The MCP client waits 55 s for Core, and a large
  attachment over a slow tunnel can take longer than that. The action keeps running
  and settles its receipt, which `get_action` and `wait_actions` read.
- Blocks pass through Core even when both workspaces are on one node.
- A node job that runs as a confined per-user account (`execUnixUser`) has its
  workspace elsewhere, so attachments, like machine transfer, do not reach it.
- An explicit `working_directory` for the child is refused together with
  attachments, because the files go to the child's own workspace.

## Tests

- `OrbCore.MissionAttachmentsTests` replays the incident. The parent is on fake
  node A and the child on fake node B; both run the node's own `FilesRequest` code.
  The test attaches a folder holding a 21 MiB file (over the 20 MiB upload cap and the
  16 MiB request cap), a nested file and a secret, plus a single file named by its
  absolute path. It checks:
  - the bytes are identical under `.paloma/attachments/`;
  - the secret stays behind and is reported;
  - a write that node B drops is retried;
  - no transfer area is left;
  - `..`, a protected file, an outside absolute path, `controller` and a missing file
    are refused or fail, with no child started;
  - a child sharing node A gets a local copy.
- The node self-test (section 8b) covers the node route: an attachment snapshot of
  named paths only, refusals, placement under `<workDir>/<child>/.paloma/attachments/`,
  an idempotent `install`, `discard`, and that the live-job fence does not apply.
