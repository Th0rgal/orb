package sh.sandboxed.dashboard.orb

import java.net.ConnectException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Mirrors `orb/tests/send-turn-running.test.ts`: a deploy must never lose or half-send a message. */
class OrbSendRetryTest {
    private val nginx502 = "<html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body>\r\n" +
        "<center><h1>502 Bad Gateway</h1></center>\r\n<hr><center>nginx/1.30.6</center>\r\n</body>\r\n</html>"

    @Test fun sendsOnceAfterTwoGatewayErrors() = runBlocking {
        val bodies = mutableListOf<String>()
        val restarting = mutableListOf<Boolean>()
        val body = """{"mission_id":"m","content":"continue","client_message_id":"msg-1"}"""
        val receipt = OrbSendRetry.untilCoreAnswers(onRestarting = { restarting.add(it) }, sleep = {}) {
            bodies.add(body)
            if (bodies.size <= 2) throw OrbError(OrbSendRetry.plainErrorDetail(502, nginx502), status = 502, body = nginx502)
            mapOf("id" to "msg-1", "queued" to false, "message_accepted" to true)
        }
        assertEquals("msg-1", receipt["id"])
        assertEquals(3, bodies.size)
        assertEquals(1, bodies.toSet().size)
        assertEquals(listOf(true, true, false), restarting)
    }

    @Test fun waitsOutAMessageCoreIsStillSettling() = runBlocking {
        var calls = 0
        val result = OrbSendRetry.untilCoreAnswers(sleep = {}) {
            calls++
            if (calls == 1) throw OrbError("message_outcome_uncertain", status = 409, body = """{"error":"message_outcome_uncertain"}""")
            "ok"
        }
        assertEquals("ok", result)
        assertEquals(2, calls)
    }

    @Test fun retriesARefusedConnection() = runBlocking {
        var calls = 0
        val result = OrbSendRetry.untilCoreAnswers(sleep = {}) {
            calls++
            if (calls == 1) throw ConnectException("Failed to connect")
            "ok"
        }
        assertEquals("ok", result)
    }

    @Test fun givesUpAfterAboutThirtySecondsInPlainWords() = runBlocking {
        var clock = 0L
        val restarting = mutableListOf<Boolean>()
        try {
            OrbSendRetry.untilCoreAnswers<Unit>(onRestarting = { restarting.add(it) }, sleep = { clock += it }, now = { clock }) {
                throw OrbError("Orb is restarting or unreachable.", status = 503)
            }
            fail("expected to give up")
        } catch (e: OrbError) {
            assertEquals(OrbSendRetry.GAVE_UP, e.message)
            assertFalse(e.message.contains("<"))
        }
        assertTrue(clock >= OrbSendRetry.CORE_RESTART_GIVE_UP_MS)
        assertTrue(clock < OrbSendRetry.CORE_RESTART_GIVE_UP_MS + 5_000)
        assertEquals(false, restarting.last())
    }

    @Test fun otherRefusalsSurfaceAtOnce() = runBlocking {
        var calls = 0
        try {
            OrbSendRetry.untilCoreAnswers<Unit>(sleep = {}) {
                calls++
                throw OrbError("local_run_busy", status = 409, body = """{"error":"local_run_busy"}""")
            }
            fail("expected the refusal")
        } catch (e: OrbError) {
            assertEquals(409, e.status)
        }
        assertEquals(1, calls)
    }

    @Test fun coresOwnGatewayRefusalSurfacesAtOnce() = runBlocking {
        var calls = 0
        try {
            OrbSendRetry.untilCoreAnswers<Unit>(sleep = {}) {
                calls++
                throw OrbError("remote node refused the job", status = 502, body = """{"error":"remote node refused the job"}""")
            }
            fail("expected the refusal")
        } catch (e: OrbError) {
            assertEquals(502, e.status)
        }
        assertEquals(1, calls)
    }

    @Test fun neverShowsAProxyPage() {
        assertEquals("Orb is restarting or unreachable. Please retry; your draft is kept.", OrbSendRetry.plainErrorDetail(502, nginx502))
        val cf521 = "Cloudflare attempted to connect to the origin web server, but the connection was refused. The origin is down, blocking Cloudflare IPs, or not accepting connections on the configured port."
        assertTrue(OrbConnection.isFastRetryableStatus(521))
        assertTrue(OrbSendRetry.isCoreRestarting(OrbError(cf521, status = 521, body = cf521)))
        assertEquals("Orb is restarting or unreachable. Please retry; your draft is kept.", OrbSendRetry.plainErrorDetail(521, cf521))
        assertFalse(OrbSendRetry.plainErrorDetail(500, "<!DOCTYPE html><p>x</p>").contains("<"))
        assertEquals("""{"error":"x"}""", OrbSendRetry.plainErrorDetail(409, """{"error":"x"}"""))
    }
}
