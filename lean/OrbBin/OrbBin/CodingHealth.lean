import OrbBin.Json

namespace OrbBin.CodingHealth

open OrbBin.Json

/-- Advisory observations only. Rebuild the four public fields at each trust
    boundary, tolerating one missed six-minute check. Unknown is never ready. -/
def project (receipt : JVal) (now : UInt64) : JVal := Id.run do
  let some fields := receipt.asObj? | return .null
  if fields.size != 4 then return .null
  let some checked := receipt.fieldNat? "checked_at" | return .null
  if checked == 0 || checked > now.toNat || now.toNat - checked > 900 then return .null
  let some github := receipt.fieldBool? "github" | return .null
  let some signing := receipt.fieldBool? "signing" | return .null
  let ready := github && signing
  if receipt.fieldBool? "ready" != some ready then return .null
  return .obj #[("ready", .bool ready), ("github", .bool github),
    ("signing", .bool signing), ("checked_at", JVal.nat checked)]

end OrbBin.CodingHealth
