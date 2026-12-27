/-
  OrbBin.GitWorkspaceTest: what the changes view reads back from git (part of `orb-bin-test`).
-/
import OrbBin.GitWorkspace

namespace OrbBin.GitWorkspaceTest

open OrbBin.GitWorkspace

private def assertTrue (label : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw <| IO.userError s!"FAIL [{label}]: expected true"
  IO.println s!"  [OK] {label}"

private def assertEq {α : Type} [BEq α] [Repr α] (label : String) (got expected : α) : IO Unit := do
  if got != expected then
    throw <| IO.userError s!"FAIL [{label}]: got {repr got}, expected {repr expected}"
  IO.println s!"  [OK] {label}"

/-- Changed files keep their line counts and patch whatever git makes of their names. -/
def testDiffOfUnusualNames : IO Unit := do
  let tmp ← IO.FS.createTempDir
  let dir := tmp / "repo"
  IO.FS.createDirAll (dir / "a b")
  let git (args : Array String) : IO Unit := do
    let out ← IO.Process.output { cmd := "git", args := #["-C", dir.toString] ++ args }
    if out.exitCode != 0 then
      throw <| IO.userError s!"git {args.toList} failed: {out.stderr}"
  let body := String.join ((List.range 20).map (fun n => s!"line {n}\n"))
  git #["init", "-q", "-b", "main"]
  git #["config", "user.email", "bin@orb.local"]
  git #["config", "user.name", "Orb"]
  for name in #["café.txt", "with \"quotes\".txt", "a b/c.txt", "before.txt", "becomes-link"] do
    IO.FS.writeFile (dir / name) body
  git #["add", "-A"]
  git #["commit", "-q", "-m", "init"]
  for name in #["café.txt", "with \"quotes\".txt", "a b/c.txt"] do
    IO.FS.writeFile (dir / name) (body ++ "added\n")
  IO.FS.rename (dir / "before.txt") (dir / "after.txt")
  IO.FS.writeFile (dir / "after.txt") (body ++ "added\n")
  IO.FS.removeFile (dir / "becomes-link")
  let _ ← IO.Process.output { cmd := "ln", args := #["-s", "after.txt", (dir / "becomes-link").toString] }
  -- The person's own settings must not change what is read back.
  git #["config", "diff.noprefix", "true"]
  git #["config", "color.ui", "always"]
  -- Nothing was committed since this far future time: only the working tree's changes are listed.
  for since? in #[none, some 4102444800] do
    match ← diffCheckpoints dir.toString (sinceEpoch? := since?) with
    | .error e => assertTrue s!"diff of unusual names: {e}" false
    | .ok report =>
      assertEq "Changed files are listed by their own names with their line counts"
        (report.files.map (fun f => (f.status, f.path, f.oldPath?, f.additions, f.deletions)))
        #[("M", "a b/c.txt", none, 1, 0), ("R", "after.txt", some "before.txt", 1, 0),
          ("M", "becomes-link", none, 1, 20), ("M", "café.txt", none, 1, 0),
          ("M", "with \"quotes\".txt", none, 1, 0)]
      assertTrue "Every changed file carries its own patch"
        (report.files.all fun f =>
          f.patch.startsWith "diff --git " && f.patch.contains (if f.path == "becomes-link" then "\n+after.txt" else "\n+added"))
  IO.FS.removeDirAll tmp

end OrbBin.GitWorkspaceTest
