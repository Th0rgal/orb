# Session refresh

Orb clients stay signed in to Core until the user signs out, changes their
password, or an administrator revokes the account. A dashboard session token
that expires is renewed without the user noticing; only a refused renewal
shows "Session expired — sign in again".

## Why

On 1 Dec 2026 the desktop signed itself out exactly 24 h after login. The
`orb-jwt-v2` token lives 24 h and nothing renewed it. The first `401` on
`/api/auth/me` made the client clear its connection, and `orb-locald` wrote
`null` over `~/.orb/connection.json`, losing the API URL. Local missions that
borrow the session (Core accounts, transcript sync) failed until the user
noticed and signed in again.

## Credentials

| Credential | Form | Lifetime | Stored by |
| --- | --- | --- | --- |
| Access token | `orb-jwt-v2:<user>:<role>:<epoch>:<exp>.<hmac>` (unchanged) | 24 h (`accessTokenTtlSec = 86400`) | desktop: `connection.json` + webview memory; Android: encrypted prefs |
| Refresh credential | `orb-rt-v1_<sessionId>_<secret>` (16 + 32 random bytes, hex) | 30 days idle (`refreshIdleTtlSec = 2592000`), renewed on every use; no absolute cap | desktop: `connection.json` (`0600`, `orb-locald` only, never handed to the webview); Android: encrypted prefs |

Core stores only `SHA-256(refresh credential)` in `auth_refresh_sessions`,
one row per signed-in client, bound to the user and to the user's
`session_epoch` at login.

## Rules (Core)

1. `POST /api/auth/login` returns, besides `token` and `expires_at`, a
   `refresh_token` and `refresh_expires_at` for a stored user. An optional
   `client` field (`desktop`, `android`, `web`; ≤ 32 chars) labels the row.
2. `POST /api/auth/refresh {"refresh_token"}` needs no bearer. It succeeds
   (`200`, same shape as login) only when the session row exists, is not
   revoked, `now < expires_at`, its `session_epoch` equals the user's current
   one, and the user exists and is not disabled. Success **rotates** the
   credential: the response carries a new `refresh_token`, the row's expiry
   becomes `now + 30 days`, and the previous credential stays accepted for
   `refreshGraceSec = 300` s so a client that lost the response can retry.
   Presenting the previous credential after the grace window is treated as
   reuse of a stolen credential and revokes the session.
3. Failure is `401` with `error` one of `refresh_invalid`, `refresh_expired`,
   `refresh_revoked`, `session_revoked` (epoch moved: password change or
   reset, role or Linux-user change, disable), `account_disabled`. A client
   must treat any `401` from this endpoint as final and any other status
   (network error, `5xx`) as transient.
4. `POST /api/auth/logout {"refresh_token"}` revokes that session. It always
   answers `200` (no oracle).
5. `POST /api/auth/change-password` bumps `session_epoch` (revoking every
   access token and every refresh session of the user) and returns a new
   access token **and** a new refresh credential for the calling client.
6. Access-token verification is unchanged: HMAC, expiry, live
   `session_epoch`, `!disabled`.

## Rules (clients: desktop and Android)

1. **Renew early.** Renew when less than half of the access token's lifetime
   is left (`exp - now < 12 h`), checked on a timer, on wake/resume, on window
   focus or app foreground, and when the network comes back. The access
   token's `exp` is read from the token itself (its fifth `:` field).
2. **Renew once on a Core 401.** A `401` from Core's own session check
   (`/api/auth/me`, or a request whose bearer Core rejected) triggers one
   renewal. Concurrent callers share one renewal (single flight). On success
   the original request is retried once with the new token.
3. **Upstream 401s never sign out.** A `401` on another path first asks
   `/api/auth/me` (which follows rule 2); it ends the session only if that
   check fails after renewal.
4. **Expired state keeps the endpoint.** If renewal returns `401` (or there is
   no refresh credential and Core rejects the token), the client enters
   "Session expired — sign in again": it drops the access token and the
   refresh credential, **keeps the API URL and the username**, and prefills
   them on the sign-in form. A transient renewal failure keeps everything and
   retries later.
5. **Never write `null` over the connection.** On desktop, `orb-locald`
   rewrites `connection.json` atomically (`0600`, temp file + rename). Clearing
   it (sign-out or expiry) writes `{"api_url", "username"}` without
   credentials. Explicit sign-out also calls `/api/auth/logout`, best effort.
6. **Renewal does not reset the client.** A renewed token for the same user
   and endpoint updates the bearer only; it does not bump the connection
   version, clear caches or restart streams.

## Desktop shape

- The webview calls `orb-locald` RPC `desktop_session_refresh {api_url,
  token}`. Under the connection lock `orb-locald` reads `connection.json`; if
  another caller already replaced `token`, it returns the saved one; otherwise
  it posts the saved refresh credential to Core and writes the result. It
  returns `{api_url, token, expires_at}`, `{expired: true}` after a `401`, or an
  error (transient). The refresh credential never reaches the webview.
- `orb-locald`'s own calls to Core (Core accounts proxy tokens, transcript
  sync, pending requests) use the token currently saved for that endpoint, so
  a long turn keeps working across a renewal.
- Without `orb-locald` (plain browser), the webview keeps the refresh
  credential in `localStorage` and calls `/api/auth/refresh` itself.

## Tests

- Core (`OrbCore/SessionRefreshTests.lean`): login issues a refresh
  credential; refresh before expiry; refresh after the access token expired;
  rotation and the grace window; reuse after grace revokes; logout revokes;
  password change revokes; disabled user refused.
- Desktop (`orb/src/sessionRefresh.test.ts`): token issued, 24 h pass while
  the app is asleep, first request → renewed transparently, saved connection
  still valid; renewal refused → expired state, API URL and username kept,
  nothing writes `null`; provider 401 does not sign out.
- `orb-locald` self-test: `desktop_session_refresh` rotates and persists,
  `401` keeps the API URL, clear never writes `null`.
- Android (`OrbSessionRefreshTest.kt`): the same sequences.
