package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Keeps the Core dashboard session alive (docs/specs/session-refresh.md).
 *
 * The access token (`orb-jwt-v2:<userId>:<role>:<epoch>:<exp>.<hmac>`) lives 24 h; the
 * refresh credential (`orb-rt-v1_<id>_<secret>`) renews it. [OrbSessionRefresher] owns
 * every renewal: early renewal, the single renewal after a Core 401, and the decision to
 * end the session. [OrbCore] is its [OrbSessionHost]: it stores the credentials and does
 * the HTTP. Neither credential is ever logged or put in a URL.
 */

/** The parts of an `orb-jwt-v2` access token a client may read. Never verifies anything. */
data class OrbAccessToken(val userId: String, val expEpochSec: Long) {
    companion object {
        private const val PREFIX = "orb-jwt-v2"

        /** Null for any bearer that is not an `orb-jwt-v2` token (GitHub/JWT/opaque tokens). */
        fun parse(token: String?): OrbAccessToken? {
            // Core also accepts `~` for `:` (RFC 6455 tchar-safe form).
            val t = token?.trim()?.replace('~', ':') ?: return null
            if (!t.startsWith("$PREFIX:")) return null
            val payload = t.substringBeforeLast('.', missingDelimiterValue = "")
            val parts = payload.split(':')
            if (parts.size < 5) return null
            val exp = parts.last().toLongOrNull() ?: return null
            val user = parts.subList(1, parts.size - 3).joinToString(":")
            if (user.isEmpty()) return null
            return OrbAccessToken(user, exp)
        }
    }
}

object OrbSessionPolicy {
    const val ACCESS_TOKEN_TTL_SEC = 86_400L

    /** Renew when less than half of the access token's lifetime is left. */
    const val RENEW_WHEN_LEFT_SEC = ACCESS_TOKEN_TTL_SEC / 2

    /** After a transient renewal failure, early renewal waits this long before trying again. */
    const val TRANSIENT_BACKOFF_SEC = 60L

    const val REFRESH_PATH = "/api/auth/refresh"
    const val LOGOUT_PATH = "/api/auth/logout"
    const val SESSION_CHECK_PATH = "/api/auth/me"

    /** Requests whose 401 never triggers a renewal (they authenticate by other means). */
    private val NO_RENEWAL_PATHS = setOf(
        "/api/auth/login", "/api/auth/change-password", REFRESH_PATH, LOGOUT_PATH,
    )

    fun needsRenewal(token: String?, nowEpochSec: Long): Boolean {
        val parsed = OrbAccessToken.parse(token) ?: return false
        return parsed.expEpochSec - nowEpochSec < RENEW_WHEN_LEFT_SEC
    }

    fun renewsOn401(path: String): Boolean = path.substringBefore('?') !in NO_RENEWAL_PATHS

    fun isSessionCheck(path: String): Boolean = path.substringBefore('?') == SESSION_CHECK_PATH
}

/** Credentials carried by a login, refresh or change-password response. */
data class OrbAuthGrant(val token: String, val refreshToken: String?) {
    companion object {
        fun from(response: OrbDict?): OrbAuthGrant? {
            val token = OrbJSON.str(response, "token")?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val refresh = OrbJSON.str(response, "refresh_token")?.trim()?.takeIf { it.isNotEmpty() }
            return OrbAuthGrant(token, refresh)
        }
    }
}

sealed class OrbRenewal {
    /** A valid bearer is in place (renewed now, or by a concurrent caller). Retry once with it. */
    data class Renewed(val token: String) : OrbRenewal()
    /** Core still accepts the bearer: the 401 came from somewhere else. Keep the session. */
    object NotSession : OrbRenewal()
    /** Core refused the renewal: the session ended, the host entered the expired state. */
    object Expired : OrbRenewal()
    /** Network error or non-401 failure: keep everything, try again later. */
    object Transient : OrbRenewal()
    /** Nothing to renew with and nothing to lose (no bearer, no credential). */
    object Unavailable : OrbRenewal()
}

interface OrbSessionHost {
    val baseURL: String
    val accessToken: String?
    val refreshToken: String?
    fun nowEpochSec(): Long

    /**
     * One HTTP exchange with Core at [baseURL], returning status and body. Network errors throw.
     * [bearer] null sends no Authorization header.
     */
    suspend fun send(method: String, baseURL: String, path: String, body: Map<String, Any?>?, bearer: String?): Pair<Int, ByteArray>

    /**
     * Stores [grant] for [baseURL] as a bearer swap (no cache, flow or stream reset).
     * Returns false when the endpoint changed meanwhile.
     */
    fun adopt(baseURL: String, grant: OrbAuthGrant): Boolean

    /** Drops both credentials for [baseURL], keeping the URL and username, and shows "Session expired". */
    fun expire(baseURL: String)

    /**
     * Renewal for Cores that issue no refresh credential: re-login with the saved password, if one
     * is saved. Returns [OrbRenewal.Unavailable] when there is none.
     */
    suspend fun legacyRelogin(baseURL: String): OrbRenewal = OrbRenewal.Unavailable
}

class OrbSessionRefresher(private val host: OrbSessionHost) {
    private val mutex = Mutex()
    @Volatile private var retryNotBeforeSec = 0L

    /**
     * Early renewal (timer, foreground, network back, before a request). Does nothing unless
     * the access token has less than half its lifetime left and a refresh credential exists.
     */
    suspend fun renewIfDue(): OrbRenewal? {
        if (!due()) return null
        return mutex.withLock {
            if (!due()) {
                host.accessToken?.let { OrbRenewal.Renewed(it) }
            } else {
                refreshLocked(host.baseURL, rejected = false)
            }
        }
    }

    private fun due(): Boolean {
        val now = host.nowEpochSec()
        // Cheapest checks first: this runs before every request; reading the credential decrypts it.
        return now >= retryNotBeforeSec &&
            OrbSessionPolicy.needsRenewal(host.accessToken, now) &&
            host.refreshToken != null
    }

    /**
     * After Core answered 401 to a request sent with [staleToken] on [path]. A 401 from Core's own
     * session check renews at once; any other 401 first asks the session check whether the bearer
     * is still valid, so upstream-provider 401s never end the session. Concurrent callers share
     * one renewal: whoever waits on the lock finds the bearer already replaced.
     */
    suspend fun recover(path: String, staleToken: String?): OrbRenewal = mutex.withLock {
        val base = host.baseURL
        val current = host.accessToken
        if (current != staleToken) {
            return@withLock if (current != null) OrbRenewal.Renewed(current) else OrbRenewal.Expired
        }
        if (current == null && host.refreshToken == null) return@withLock OrbRenewal.Unavailable
        if (!OrbSessionPolicy.isSessionCheck(path)) {
            val check = try {
                host.send("GET", base, OrbSessionPolicy.SESSION_CHECK_PATH, null, current).first
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Exception) {
                return@withLock OrbRenewal.Transient
            }
            if (check in 200..299) return@withLock OrbRenewal.NotSession
            if (check != 401) return@withLock OrbRenewal.Transient
        }
        refreshLocked(base, rejected = true)
    }

    /** [rejected]: Core already refused the current bearer, so having nothing to renew with ends the session. */
    private suspend fun refreshLocked(base: String, rejected: Boolean): OrbRenewal {
        val credential = host.refreshToken
        if (credential == null) {
            val legacy = host.legacyRelogin(base)
            return when {
                legacy is OrbRenewal.Expired || (legacy is OrbRenewal.Unavailable && rejected) -> {
                    host.expire(base)
                    OrbRenewal.Expired
                }
                else -> legacy
            }
        }
        val (status, bytes) = try {
            host.send("POST", base, OrbSessionPolicy.REFRESH_PATH, mapOf("refresh_token" to credential), null)
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Exception) {
            return transient()
        }
        return when {
            status in 200..299 -> {
                val grant = OrbAuthGrant.from(OrbJSON.dict(OrbJSON.parse(bytes)))
                if (grant == null || !host.adopt(base, grant)) {
                    transient()
                } else {
                    retryNotBeforeSec = 0L
                    OrbRenewal.Renewed(grant.token)
                }
            }
            // Any 401 from the refresh endpoint is final (spec rule 3).
            status == 401 -> {
                host.expire(base)
                OrbRenewal.Expired
            }
            else -> transient()
        }
    }

    private fun transient(): OrbRenewal {
        retryNotBeforeSec = host.nowEpochSec() + OrbSessionPolicy.TRANSIENT_BACKOFF_SEC
        return OrbRenewal.Transient
    }
}
