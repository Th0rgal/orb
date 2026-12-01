package sh.sandboxed.dashboard.orb

import java.security.MessageDigest
import java.util.Base64

// Cache identity only. Authentication remains entirely server-owned.
fun inboxAccountScope(endpoint: String, token: String?): String =
    endpoint.trimEnd('/') + ":" + sessionIdentity(token)

/**
 * Who a bearer signs in as, stable across session renewals (a renewed token for the same user
 * has the same identity). Keys caches, streams and "did the account change" guards.
 */
fun sessionIdentity(token: String?): String {
    val bearer = token.orEmpty().trim()
    val subject = tokenSubject(bearer)
    return if (subject != null) "subject:$subject" else if (bearer.isEmpty()) "anonymous" else "opaque:" + MessageDigest.getInstance("SHA-256").digest(bearer.toByteArray()).joinToString("") { "%02x".format(it) }
}

/** User of an `orb-jwt-v2` token, `sub` / `user_id` claim of a JWT bearer, or null for opaque tokens. Never verifies anything. */
fun tokenSubject(token: String?): String? {
    OrbAccessToken.parse(token)?.let { return it.userId }
    val parts = token.orEmpty().split('.')
    if (parts.size != 3) return null
    val claims = try {
        OrbJSON.dict(OrbJSON.parse(Base64.getUrlDecoder().decode(parts[1])))
    } catch (_: IllegalArgumentException) {
        null // not base64url: treat as an opaque token
    }
    return (claims?.get("sub") ?: claims?.get("user_id"))?.toString()?.takeIf { it.isNotBlank() }
}
