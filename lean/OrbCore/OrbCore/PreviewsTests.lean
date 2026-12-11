/-
  OrbCore.PreviewsTests: Unit tests for managed mission preview parsing,
  token hashing/verification, cookie extraction, redirect rewriting, and SQLite TTL pruning.
-/
import OrbCore.Previews

namespace OrbCore.PreviewsTests

open OrbCore.Previews

private def assertTrue (msg : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw <| IO.userError s!"[PreviewsTests] FAIL: {msg}"

def run (store : OrbCore.Store.CoreStore) : IO Unit := do
  -- 1. Path parsing
  assertTrue "root preview path" (parsePreviewPath? "/previews/abc123" == some ("abc123", "/"))
  assertTrue "trailing slash preview path" (parsePreviewPath? "/previews/abc123/" == some ("abc123", "/"))
  assertTrue "nested preview path" (parsePreviewPath? "/previews/abc123/foo/bar.js" == some ("abc123", "/foo/bar.js"))
  assertTrue "reject traversal id" (parsePreviewPath? "/previews/../etc/passwd" == none)
  assertTrue "reject non-preview path" (parsePreviewPath? "/api/previews/abc123" == none)

  -- 2. Query & cookie helpers
  assertTrue "extract token param" (extractQueryParam? "a=1&token=xyz99&b=2" "token" == some "xyz99")
  assertTrue "strip token preserves others" (stripQueryParam "a=1&token=xyz99&b=2" "token" == "a=1&b=2")
  assertTrue "parse cookie value" (parseCookieValue? "foo=bar; orb_preview_abc=secret123; baz=1" "orb_preview_abc" == some "secret123")
  assertTrue "parse missing cookie" (parseCookieValue? "foo=bar" "orb_preview_abc" == none)

  -- 3. Redirect rewriting
  assertTrue "rewrite root-relative location" (rewriteLocationHeader "abc123" "/login" == "/previews/abc123/login")
  assertTrue "preserve already-prefixed location" (rewriteLocationHeader "abc123" "/previews/abc123/ok" == "/previews/abc123/ok")
  assertTrue "preserve absolute https location" (rewriteLocationHeader "abc123" "https://example.com/x" == "https://example.com/x")
  assertTrue "preserve protocol-relative location" (rewriteLocationHeader "abc123" "//cdn.example.com/x" == "//cdn.example.com/x")

  -- 4. Token hashing & constant-time verify
  let tok := "0123456789abcdef0123456789abcdef"
  let h := hashPreviewToken tok
  assertTrue "valid token verifies" (verifyPreviewToken tok h)
  assertTrue "wrong token rejected" (!verifyPreviewToken "wrong-token" h)
  assertTrue "empty token rejected" (!verifyPreviewToken "" h)

  -- 5. SQLite persistence & TTL expiration
  let now : UInt64 := 1_760_000_000
  let pRec : PreviewRecord := {
    id := "testprev01"
    missionId := "11111111-1111-4111-8111-111111111111"
    nodeId := "ashur"
    label := "Lattiqa preview"
    port := 3100
    tokenHash := h
    cwd := "/tmp"
    command := "python3 -m http.server 3100"
    createdAt := now
    expiresAt := now + 3600
  }
  match ← insertPreviewRecord store pRec with
  | .ok () => pure ()
  | .error e => throw <| IO.userError s!"[PreviewsTests] insert failed: {e}"
  let found? ← lookupPreviewRecord? store "testprev01" (now + 10)
  assertTrue "lookup active preview" (found?.map (·.port) == some 3100)
  let listed ← listPreviewRecords store (some pRec.missionId) (now + 10)
  assertTrue "list active preview" (listed.any (fun r => r.id == "testprev01"))
  let expired? ← lookupPreviewRecord? store "testprev01" (now + 3601)
  assertTrue "expired preview pruned on lookup" expired?.isNone
  let listedAfter ← listPreviewRecords store (some pRec.missionId) (now + 3601)
  assertTrue "expired preview absent from list" (!listedAfter.any (fun r => r.id == "testprev01"))
  IO.println "[PreviewsTests] all assertions passed"

end OrbCore.PreviewsTests
