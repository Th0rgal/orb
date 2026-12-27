import OrbBin.CodingHealth

namespace OrbNode.DevelopmentIdentity

open OrbBin.Json

@[extern "orb_node_coding_home"]
private opaque codingHome : IO String

@[extern "orb_node_identity_metadata"]
private opaque metadata (path : @& String) : IO ByteArray

private def receipt? (path : System.FilePath) : IO (Option JVal) := do
  let bytes ← metadata path.toString
  if bytes.size == 0 then return none
  return (parseBytes bytes).toOption

/-- Only the enrolled service account's coding-only generation is eligible.
    This check supplies no authority to another UID or to a job-controlled path. -/
def codingRoot? : IO (Option System.FilePath) := do
  let home ← codingHome
  if home.isEmpty then return none
  let root := System.FilePath.mk home / ".config" / "sandboxed-sh" / "development-identity"
  let some receipt ← receipt? (root / "current" / "receipt.json") | return none
  if receipt.fieldBool? "coding_only" != some true then return none
  return some root

def health (now : UInt64) : IO JVal := do
  let some root ← codingRoot? | return .null
  let some receipt ← receipt? (root / "health.json") | return .null
  return OrbBin.CodingHealth.project receipt now

end OrbNode.DevelopmentIdentity
