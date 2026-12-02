package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Replays docs/specs/session-refresh.md against [OrbSessionRefresher] with a fake Core.
 * [call] mirrors `OrbCore.request`: early renewal first, then one renewal and one retry on a 401.
 */
class OrbSessionRefreshTest {
    private val base = "https://core.test"
    private val t0 = 1_800_000_000L

    private fun accessToken(user: String, exp: Long, nonce: Int = 0) = "orb-jwt-v2:$user:admin:1:$exp.hmac$nonce"

    /** Fake Core + the client's stored session (the role OrbCore plays). */
    private inner class FakeCore : OrbSessionHost {
        var now = t0
        var refreshStatus: Int? = null // forced status for /api/auth/refresh
        var refreshNetworkDown = false
        var refreshDelayMs = 0L
        val refreshCalls = AtomicInteger(0)
        val meCalls = AtomicInteger(0)
        private var issued = 0
        val validTokens: MutableSet<String> = ConcurrentHashMap.newKeySet()
        val validRefresh: MutableSet<String> = ConcurrentHashMap.newKeySet()

        // Client-side stored state.
        override var baseURL = base
        var username: String? = "thomas"
        @Volatile var token: String? = null
        @Volatile var refresh: String? = null
        var expired = false

        override val accessToken: String? get() = token
        override val refreshToken: String? get() = refresh
        override fun nowEpochSec() = now

        fun login(user: String = "u1") {
            val g = issue(user)
            token = g.token
            refresh = g.refreshToken
        }

        private fun issue(user: String): OrbAuthGrant {
            issued += 1
            val t = accessToken(user, now + OrbSessionPolicy.ACCESS_TOKEN_TTL_SEC, issued)
            val r = "orb-rt-v1_${"%032x".format(issued)}_secret$issued"
            validTokens += t
            validRefresh += r
            return OrbAuthGrant(t, r)
        }

        fun accepts(bearer: String?): Boolean {
            val p = OrbAccessToken.parse(bearer) ?: return false
            return bearer in validTokens && now < p.expEpochSec
        }

        override suspend fun send(method: String, baseURL: String, path: String, body: Map<String, Any?>?, bearer: String?): Pair<Int, ByteArray> {
            when (path) {
                OrbSessionPolicy.SESSION_CHECK_PATH -> {
                    meCalls.incrementAndGet()
                    return (if (accepts(bearer)) 200 else 401) to "{}".toByteArray()
                }
                OrbSessionPolicy.REFRESH_PATH -> {
                    refreshCalls.incrementAndGet()
                    if (refreshDelayMs > 0) delay(refreshDelayMs)
                    if (refreshNetworkDown) throw IOException("network is unreachable")
                    refreshStatus?.let { return it to """{"error":"refresh_revoked"}""".toByteArray() }
                    val presented = body?.get("refresh_token") as? String
                    if (presented == null || presented !in validRefresh) {
                        return 401 to """{"error":"refresh_invalid"}""".toByteArray()
                    }
                    validRefresh -= presented
                    val user = OrbAccessToken.parse(token)?.userId ?: "u1"
                    val g = issue(user)
                    val json = """{"token":"${g.token}","refresh_token":"${g.refreshToken}","exp":${now + 86400},"refresh_expires_at":${now + 2592000}}"""
                    return 200 to json.toByteArray()
                }
            }
            error("unexpected $path")
        }

        override fun adopt(baseURL: String, grant: OrbAuthGrant): Boolean {
            if (baseURL != this.baseURL) return false
            token = grant.token
            refresh = grant.refreshToken
            return true
        }

        override fun expire(baseURL: String) {
            token = null
            refresh = null
            expired = true
        }

        /**
         * A Core request. [upstream401] simulates a route whose 401 comes from an upstream
         * provider even though Core accepted the bearer.
         */
        suspend fun call(path: String, refresher: OrbSessionRefresher, upstream401: Boolean = false): Int {
            refresher.renewIfDue()
            suspend fun once(): Int = if (!accepts(token) || upstream401) 401 else 200
            val sent = token
            val first = once()
            if (first != 401 || !OrbSessionPolicy.renewsOn401(path)) return first
            return if (refresher.recover(path, sent) is OrbRenewal.Renewed) once() else first
        }
    }

    @Test fun parsesOrbJwtV2() {
        val t = accessToken("user:with:colons", 1_900_000_000L)
        assertEquals(OrbAccessToken("user:with:colons", 1_900_000_000L), OrbAccessToken.parse(t))
        assertEquals("u.1", OrbAccessToken.parse("orb-jwt-v2~u.1~member~3~42.abcd")?.userId)
        assertNull(OrbAccessToken.parse("header.payload.sig"))
        assertNull(OrbAccessToken.parse("opaque"))
        assertNull(OrbAccessToken.parse(null))
    }

    @Test fun renewsWhenLessThanHalfTheLifetimeIsLeft() {
        val t = accessToken("u1", t0 + 86_400)
        assertFalse(OrbSessionPolicy.needsRenewal(t, t0))
        assertFalse(OrbSessionPolicy.needsRenewal(t, t0 + 43_200))
        assertTrue(OrbSessionPolicy.needsRenewal(t, t0 + 43_201))
        assertTrue(OrbSessionPolicy.needsRenewal(t, t0 + 200_000))
        assertFalse(OrbSessionPolicy.needsRenewal("opaque-github-token", t0))
    }

    @Test fun renewalKeepsTheAccountIdentityAndCacheScope() {
        val a = accessToken("u1", t0 + 10, 1)
        val b = accessToken("u1", t0 + 90_000, 2)
        assertEquals(sessionIdentity(a), sessionIdentity(b))
        assertEquals(inboxAccountScope(base, a), inboxAccountScope(base, b))
        assertNotEquals(sessionIdentity(a), sessionIdentity(accessToken("u2", t0 + 10)))
        OrbDisk.setAccountScope(base, a)
        val scopeA = OrbDisk.currentScope()
        OrbDisk.setAccountScope(base, b)
        assertEquals(scopeA, OrbDisk.currentScope())
        OrbDisk.setAccountScope(base, accessToken("u2", t0 + 10))
        assertNotEquals(scopeA, OrbDisk.currentScope())
    }

    @Test fun tokenIssuedThenAsleep24hFirstRequestRenewsTransparently() = runBlocking {
        val core = FakeCore()
        core.login()
        val firstToken = core.token
        val firstRefresh = core.refresh
        val refresher = OrbSessionRefresher(core)

        core.now = t0 + 24 * 3600 + 60 // the phone slept past the token's expiry
        assertEquals(200, core.call("/api/control/missions", refresher))

        assertEquals(1, core.refreshCalls.get())
        assertNotEquals(firstToken, core.token)
        assertNotEquals(firstRefresh, core.refresh)
        assertTrue(core.refresh!!.startsWith("orb-rt-v1_"))
        assertTrue(core.accepts(core.token))
        assertFalse(core.expired)
        assertEquals(base, core.baseURL)
    }

    @Test fun core401RenewsOnceAndRetries() = runBlocking {
        val core = FakeCore()
        core.login()
        val refresher = OrbSessionRefresher(core)
        core.validTokens.clear() // Core rejects the bearer before it is due (e.g. restart with new epoch window)
        assertEquals(200, core.call("/api/projects", refresher))
        assertEquals(1, core.refreshCalls.get())
        assertEquals(1, core.meCalls.get()) // a 401 on another path asks the session check first
    }

    @Test fun sessionCheck401RenewsWithoutAskingItselfAgain() = runBlocking {
        val core = FakeCore()
        core.login()
        val refresher = OrbSessionRefresher(core)
        core.validTokens.clear()
        assertEquals(200, core.call(OrbSessionPolicy.SESSION_CHECK_PATH, refresher))
        assertEquals(0, core.meCalls.get())
        assertEquals(1, core.refreshCalls.get())
    }

    @Test fun refusedRenewalEntersExpiredStateAndKeepsUrlAndUsername() = runBlocking {
        val core = FakeCore()
        core.login()
        val refresher = OrbSessionRefresher(core)
        core.now = t0 + 25 * 3600
        core.validRefresh.clear() // session revoked on Core

        assertEquals(401, core.call("/api/control/missions", refresher))

        assertTrue(core.expired)
        assertNull(core.token)
        assertNull(core.refresh)
        assertEquals(base, core.baseURL)
        assertEquals("thomas", core.username)
        assertEquals(1, core.refreshCalls.get())
    }

    @Test fun transientRenewalFailureKeepsEverythingAndBacksOff() = runBlocking {
        val core = FakeCore()
        core.login()
        val token = core.token
        val refresh = core.refresh
        val refresher = OrbSessionRefresher(core)
        core.now = t0 + 13 * 3600 // due, still valid

        core.refreshStatus = 503
        assertEquals(OrbRenewal.Transient, refresher.renewIfDue())
        core.refreshStatus = null
        core.refreshNetworkDown = true
        assertNull(refresher.renewIfDue()) // backing off
        assertEquals(1, core.refreshCalls.get())
        assertEquals(token, core.token)
        assertEquals(refresh, core.refresh)
        assertFalse(core.expired)

        core.refreshNetworkDown = false
        core.now += OrbSessionPolicy.TRANSIENT_BACKOFF_SEC
        assertTrue(refresher.renewIfDue() is OrbRenewal.Renewed)
        assertNotEquals(token, core.token)
    }

    @Test fun provider401DoesNotSignOut() = runBlocking {
        val core = FakeCore()
        core.login()
        val token = core.token
        val refresher = OrbSessionRefresher(core)

        assertEquals(401, core.call("/api/ai/providers/test", refresher, upstream401 = true))

        assertEquals(1, core.meCalls.get())
        assertEquals(0, core.refreshCalls.get())
        assertEquals(token, core.token)
        assertFalse(core.expired)
    }

    @Test fun concurrent401sShareOneRenewal() = runBlocking {
        val core = FakeCore()
        core.login()
        val refresher = OrbSessionRefresher(core)
        core.refreshDelayMs = 50
        core.validTokens.clear()

        val results = (1..8).map { i ->
            async(Dispatchers.Default) { core.call("/api/path/$i", refresher) }
        }.awaitAll()

        assertTrue(results.all { it == 200 })
        assertEquals(1, core.refreshCalls.get())
        assertFalse(core.expired)
    }

    @Test fun earlyRenewalDoesNothingBeforeHalfLifeOrWithoutCredential() = runBlocking {
        val core = FakeCore()
        core.login()
        val refresher = OrbSessionRefresher(core)
        core.now = t0 + 3600
        assertNull(refresher.renewIfDue())
        core.refresh = null // an older Core issued no refresh credential
        core.now = t0 + 20 * 3600
        assertNull(refresher.renewIfDue())
        assertEquals(0, core.refreshCalls.get())
    }

    @Test fun olderCoreWithoutRefreshCredentialExpiresOnlyWhenCoreRejectsTheToken() = runBlocking {
        val core = FakeCore()
        core.login()
        core.refresh = null
        val refresher = OrbSessionRefresher(core)
        assertEquals(200, core.call("/api/projects", refresher))
        assertFalse(core.expired)

        core.now = t0 + 25 * 3600
        assertEquals(401, core.call("/api/projects", refresher))
        assertTrue(core.expired)
        assertEquals(base, core.baseURL)
        assertEquals(0, core.refreshCalls.get())
    }

    @Test fun refreshNeverRenewsAuthEndpoints() {
        assertFalse(OrbSessionPolicy.renewsOn401("/api/auth/login"))
        assertFalse(OrbSessionPolicy.renewsOn401("/api/auth/refresh"))
        assertFalse(OrbSessionPolicy.renewsOn401("/api/auth/logout"))
        assertFalse(OrbSessionPolicy.renewsOn401("/api/auth/change-password"))
        assertTrue(OrbSessionPolicy.renewsOn401("/api/auth/me"))
        assertTrue(OrbSessionPolicy.renewsOn401("/api/control/missions?limit=1"))
    }

    @Test fun expiredCardKeepsTheServerAndOffersSignIn() {
        val issue = OrbConnection.sessionExpired("$base/")
        assertEquals(base, issue.serverURL)
        assertEquals("Sign in", issue.actionLabel)
        assertTrue(issue.title.startsWith("Session expired"))
    }
}
