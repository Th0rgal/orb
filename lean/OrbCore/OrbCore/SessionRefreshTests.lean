import OrbCore.Control

/-! Session refresh (`docs/specs/session-refresh.md`): a signed-in client renews its 24 h
access token with a rotating refresh credential, including after the access token expired;
sign-out, password change and disable revoke it. -/

namespace OrbCore.SessionRefreshTests

open OrbCore.Store OrbCore.Control OrbBin.Json LeanSys.Http

private def check (condition : Bool) (label : String) : IO Unit := do
  unless condition do throw (IO.userError s!"session refresh: {label}")

def run (root : String) : IO Unit := do
  let .ok store ← openCoreStore (root ++ "/session-refresh")
    | throw (IO.userError "session refresh fixture store")
  try
    let t0 : UInt64 := 1764573060
    let .ok _ ← createUserRecord store "thomas" "synthetic-password-1" "admin" none none "t0"
      | throw (IO.userError "user fixture")
    let st : CoreAppState := {
      bootstrapAdminId := "", cfg := { instanceName := "dev", jwtSecret := "synthetic-refresh-jwt-secret" },
      store := store, searchIdx? := none, managedRef := ← IO.mkRef {}, chainsRef := ← IO.mkRef #[],
      proxyCooldownsRef := ← IO.mkRef #[], seqRef := ← IO.mkRef 1 }
    let send (method path bearer : String) (body : JVal) (now : UInt64) : IO (Nat × JVal) := do
      let payload := renderCompact body
      let auth := if bearer.isEmpty then "" else s!"Authorization: Bearer {bearer}\r\n"
      let wire := s!"{method} {path} HTTP/1.1\r\nHost: localhost\r\n{auth}Content-Type: application/json\r\nContent-Length: {payload.utf8ByteSize}\r\n\r\n{payload}"
      let .ok request := parseRequest wire.toUTF8 none | throw (IO.userError "session refresh request")
      let .ok response ← dispatchCoreRequest st request now | throw (IO.userError "session refresh dispatch")
      return (response.status, (parseBytes response.body).toOption.getD .null)
    let login (password : String) (now : UInt64) : IO (String × String) := do
      let (code, doc) ← send "POST" "/api/auth/login" ""
        (.obj #[("username", .str "thomas"), ("password", .str password), ("client", .str "desktop")]) now
      check (code == 200) "login succeeds"
      let tok := (doc.fieldStr? "token").getD ""
      let rt := (doc.fieldStr? "refresh_token").getD ""
      check (tok.startsWith "orb-jwt-v2:" && rt.startsWith refreshTokenPrefix &&
        doc.fieldUInt64? "expires_at" == some (now + accessTokenTtlSec) &&
        doc.fieldUInt64? "refresh_expires_at" == some (now + refreshIdleTtlSec))
        "login issues a 24 h access token and a 30-day refresh credential"
      return (tok, rt)
    let refresh (rt : String) (now : UInt64) : IO (Nat × JVal) :=
      send "POST" "/api/auth/refresh" "" (.obj #[("refresh_token", .str rt)]) now
    let me (tok : String) (now : UInt64) : IO Nat := do
      return (← send "GET" "/api/auth/me" tok (.obj #[]) now).1
    let errorOf (doc : JVal) : String := (doc.fieldStr? "error").getD ""

    -- 1 Dec 2026: signed in, the app stays open, the laptop sleeps.
    let (tok1, rt1) ← login "synthetic-password-1" t0
    check ((← me tok1 (t0 + 60)) == 200) "fresh access token works"
    -- Renewal before expiry (the client renews at half the lifetime).
    let half := t0 + accessTokenTtlSec / 2
    let (c2, d2) ← refresh rt1 half
    let tok2 := (d2.fieldStr? "token").getD ""
    let rt2 := (d2.fieldStr? "refresh_token").getD ""
    check (c2 == 200 && tok2 != tok1 && rt2.startsWith refreshTokenPrefix && rt2 != rt1 &&
      d2.fieldUInt64? "expires_at" == some (half + accessTokenTtlSec) &&
      (d2.field? "user").isSome) "refresh before expiry rotates both credentials"
    check ((← me tok2 (half + 1)) == 200) "renewed access token works"
    -- 24 h pass asleep: the access token expired, the refresh credential did not.
    let wake := half + accessTokenTtlSec + 1
    check ((← me tok2 wake) == 401) "expired access token is refused"
    let (c3, d3) ← refresh rt2 wake
    let tok3 := (d3.fieldStr? "token").getD ""
    let rt3 := (d3.fieldStr? "refresh_token").getD ""
    check (c3 == 200 && (← me tok3 (wake + 1)) == 200) "refresh after the access token expired restores the session"
    -- Lost response: the replaced credential is accepted again inside the grace window.
    let (c4, d4) ← refresh rt2 (wake + refreshGraceSec - 1)
    let rt4 := (d4.fieldStr? "refresh_token").getD ""
    check (c4 == 200 && rt4 != rt3) "previous credential is accepted within the grace window"
    -- After the grace window the same replaced credential means theft: the session ends.
    let (c5, d5) ← refresh rt2 (wake + refreshGraceSec + 10)
    check (c5 == 401 && errorOf d5 == "refresh_revoked") "reuse after the grace window is refused"
    let (c6, d6) ← refresh rt4 (wake + refreshGraceSec + 11)
    check (c6 == 401 && errorOf d6 == "refresh_revoked") "reuse revokes the whole session"
    check ((← refresh rt1 (wake + 1)).1 == 401) "an older credential is never accepted"

    -- Malformed and unknown credentials.
    for bad in #["", "orb-rt-v1_zz", tok1, refreshTokenPrefix ++ String.ofList (List.replicate 32 'a') ++ "_" ++
        String.ofList (List.replicate 64 'b')] do
      let (cb, db) ← refresh bad t0
      check (cb == 401 && errorOf db == "refresh_invalid") "malformed or unknown credential is refused"

    -- Sign-out revokes the client's session; logout never reveals anything.
    let (_, rtL) ← login "synthetic-password-1" (t0 + 100)
    check ((← send "POST" "/api/auth/logout" "" (.obj #[("refresh_token", .str rtL)]) (t0 + 101)).1 == 200) "logout succeeds"
    check ((← send "POST" "/api/auth/logout" "" (.obj #[("refresh_token", .str "nonsense")]) (t0 + 101)).1 == 200)
      "logout of an unknown credential is indistinguishable"
    let (cL, dL) ← refresh rtL (t0 + 102)
    check (cL == 401 && errorOf dL == "refresh_revoked") "signed-out credential is refused"

    -- Idle expiry.
    let (_, rtE) ← login "synthetic-password-1" (t0 + 200)
    let (cE, dE) ← refresh rtE (t0 + 200 + refreshIdleTtlSec)
    check (cE == 401 && errorOf dE == "refresh_expired") "an idle session expires after 30 days"

    -- Password change bumps the session epoch: every other session ends, this client gets a new one.
    let (_, rtOther) ← login "synthetic-password-1" (t0 + 300)
    let (tokP, rtP) ← login "synthetic-password-1" (t0 + 300)
    let (cP, dP) ← send "POST" "/api/auth/change-password" tokP
      (.obj #[("current_password", .str "synthetic-password-1"), ("new_password", .str "synthetic-password-2"),
        ("client", .str "desktop")]) (t0 + 301)
    let rtNew := (dP.fieldStr? "refresh_token").getD ""
    check (cP == 200 && rtNew.startsWith refreshTokenPrefix) "password change returns a new refresh credential"
    for old in #[rtOther, rtP] do
      let (co, dO) ← refresh old (t0 + 302)
      check (co == 401 && errorOf dO == "session_revoked") "password change revokes earlier refresh sessions"
    check ((← refresh rtNew (t0 + 303)).1 == 200) "the new session renews"

    -- Disabling the account ends its sessions (keep a second admin so disabling is permitted).
    let .ok _ ← createUserRecord store "admin2" "synthetic-password-admin2" "admin" none none "t0"
      | throw (IO.userError "second admin fixture")
    let (_, rtD) ← login "synthetic-password-2" (t0 + 400)
    let some u ← getUserByUsername? store "thomas" | throw (IO.userError "user lookup")
    let .ok _ ← updateUserRecord store u.id none none (some true) none "t1" | throw (IO.userError "disable user")
    let (cD, dD) ← refresh rtD (t0 + 401)
    check (cD == 401 && (errorOf dD == "session_revoked" || errorOf dD == "account_disabled"))
      "a disabled account cannot renew"
  finally
    closeCoreStore store

end OrbCore.SessionRefreshTests
