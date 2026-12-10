/-
  OrbCore.GoogleAiPlanSignIn: the record of a Google AI Ultra plan sign-in in progress on Core
  (`0 import Lean`). Kept apart from `OrbCore.GoogleAiPlanAccounts` so `OrbCore.ProcessState` can
  hold the registry of sign-ins without naming process or file types itself.
-/
namespace OrbCore.GoogleAiPlanAccounts

abbrev SignInChild := IO.Process.Child { stdin := .null, stdout := .piped, stderr := .null }

/-- One harness sign-in in progress: the harness's own login under `script` (a pty), in a private
    directory, waiting for the address the user pastes. -/
structure SignIn where
  id : String
  account : String
  harness : String
  userId : String
  dir : String
  bin : String
  url : String
  startedAt : Nat
  input : IO.FS.Handle
  child : SignInChild
  output : IO.Ref String
  /-- `waiting` (for the paste), `completing` (the harness exchanges the code), `completed` or
      `failed`, with a message. A finished sign-in stays answerable until it expires. -/
  phase : IO.Ref (String × String)

end OrbCore.GoogleAiPlanAccounts
