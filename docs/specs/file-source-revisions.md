# File source revisions

A document and every chunk read through its selected source must use the same
mission, workspace, machine, owner and root. Moving away and back invalidates
old choices. Starting a new job on the same binding keeps the choice valid.

## POST /api/file-resources

- `roots` returns an opaque nonempty string `source_revision` on each available
  entry in `sources`. A remote entry's `path` is the actual root on the node.
- `resolve`, `list`, `search`, `read` and `download` return `source_revision` at
  the top level of the successful JSON object for a selected source. Downloads
  keep the existing `bytes`, `next` and `size` fields.
- Echo the revision with the exact `source` ID on subsequent requests,
  including all chunks and links inside a document. Clients starting from
  `resolve` can pin its reply. Cache by account, mission, source and revision.
  Reject a changed or missing reply revision once pinned. On HTTP 409,
  discard partial bytes and offer to refresh roots. Never retry unpinned.
- A missing source revision allows legacy clients and initial discovery.
  Explicit null, an empty string, a non-string or a revision without a
  nonempty source ID is HTTP 400. A vanished named source is HTTP 404 when
  unpinned and 409 when pinned. An absent default is HTTP 404.
  Mission access checks precede selection.
  Only omitted or null mission IDs allow generic controller browsing.
  An older Core cannot guarantee this contract.

## Implementation and limits

`OrbCore.ResourcesAndSystem` checks the machine binding before dispatch,
then `pinFileReply` checks the full revision before returning bytes.
`pinnedFileReply_iff` proves both refusal and progress for arbitrary revisions.
`pinnedFileReply_jobRotation` proves that changing only the job preserves
that decision. These proofs assume correct input bindings. They do not prove
digest collision resistance, filesystem immutability or authorization.

Core uses the latest committed or activated transfer. A client destination
has no Core workspace. A node destination uses its verified
`/machine-transfer/browse` directory, before and after its first job.
Activation writes that directory to `working_directory`, which remote dispatch
selects ahead of fork tags. Fork access checks still apply. Other node
workspaces use the mission or fork owner's job browser. Core requests
`report_workspace_path: true` so the node reports `workspace_path` on the
same operation. For older nodes Core discards the first unstamped reply and
brackets a fresh read with matching roots probes. This assumes a legacy job
cannot switch roots and switch back between probes. Core rechecks the selected
binding after I/O before publishing a successful response.
This revision identifies a workspace, not a file snapshot. In-place writes
or replacement of a directory under the same name are outside this guarantee.

`OrbCore.FileResourcesTests` exercises changed remote roots, legacy nodes,
same-path local replacement, cross-mission pins, a transfer to a client and
back to the node, and unscoped browsing. `OrbNode.SelfTest` verifies opt-in
reporting of the actual borrowed root. Removing either the revision guard
or the active destination route should fail those traces.
