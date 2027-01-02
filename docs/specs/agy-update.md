# Antigravity executable promotion

On 23 December 2026 Core's agy had a valid x86-64 ELF prefix but could
not execute. A failed version probe became version 1.5.18. Nippur
accepted the checksum and repeated installs displaced the rollback copy.

* The system updater runs self-update on a private copy. Only a successful
  update and version probe may change the live path or previous copy.
* Core must leave the download URL empty when automatic version discovery
  fails. An explicit version can describe a cross-compiled release.
* The node must run the staged raw agy on the destination filesystem and
  match the advertised version before replacing either executable. A failed
  probe leaves the managed link and both generations unchanged. The next
  successful idle sync may promote a repaired release.

Covered by UpdateSafety, NodeReleaseTests and AutoUpdateTests.
