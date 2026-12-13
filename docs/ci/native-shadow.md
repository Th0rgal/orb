# Inspect the native build graph

Run from the Orb checkout with both Git histories available. Use a base
commit and its synthetic merge commit. For a local example on master run

```sh
python3 scripts/ci_native_shadow.py --base HEAD^ --head HEAD
python3 scripts/ci_native_shadow.py --replay 20 --head HEAD
python3 scripts/test_ci_native_shadow.py
```

The first command reports a single comparison. Replay emits one JSON line per
first-parent change, newest first. It uses today's planner code with each
snapshot's own domain table. It reads Git objects without checking out or
executing historical sources. The report never controls workflow outputs,
test execution, artifact certification or deployment.

- `affected` names staged executables, self-tests and the separate native
  desktop reached through either snapshot. The graph follows Lean imports,
  literal embedded files and Lake executable roots including `exeName`.
  Renames are a removal and an addition. A direct executable also brings in
  the peers and integration tests listed in `IPC_GROUPS`. For example, a
  change to `sandboxed-mcp` can affect the local daemon that starts it.
  This predicts checks to exercise, not a byte change in each peer.
- `jobs` keeps the union of both domain selections and adds cross-platform
  consumers. For example, JSON under `orb/src` embedded in a Lean desktop
  module affects both web and native checks.
- `fallback` requests all work when a graph or diff is unavailable, an input
  is unclassified, or a change touches unsupported native inputs such as
  C shims, package metadata or runtime fixtures. Embedding a native fixture
  does not rule out other readers. Unresolved includes and compile-time I/O
  markers such as `run_io` or `elab` also force full fallback. Inspect `reasons`.
- `no_import_path` means only that the graph found no static executable
  dependency or listed IPC relationship. A library build may still elaborate the module. Proof audits,
  generated bindings, runtime file reads and integration tests may depend on
  it. The scanner recognizes Orb's existing Lake declarations and Lean
  headers. It cannot certify arbitrary Lean metaprogramming or build scripts.

Keep full checks running. Compare candidate results with actual compiled
dependencies, test failures and artifact consumers before considering any
selection change. Preserve a minimal fixture for every unexplained omission.
Historical replay alone cannot establish that the graph is complete.
