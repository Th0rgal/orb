package sh.sandboxed.dashboard.orb

import androidx.test.core.app.ApplicationProvider
import java.io.InterruptedIOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class OrbTransferDispatchTest {
    private enum class Retry { Core, OkHttp, Renewal, SessionCheck, Read, Acknowledged }

    private fun exercise(retry: Retry, change: Boolean, transient: Boolean = false) {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val active = AtomicBoolean(true)
        // A superseded attempt stays abandoned even if the same account returns.
        val current = { if (transient) active.getAndSet(true) else active.get() }
        val seen = CopyOnWriteArrayList<String>()
        val renewed = AtomicBoolean(false)
        val server = ServerSocket(0, 4, InetAddress.getByName("127.0.0.1"))
        val base = "http://127.0.0.1:${server.localPort}"
        val token = "orb-jwt-v2:test:admin:1:4102444800.fake"
        val previousBase = core.baseURL
        val previousToken = core.token
        val withSession = retry == Retry.Renewal || retry == Retry.SessionCheck
        if (withSession) {
            core.baseURL = base
            core.token = token
        }
        val worker = thread(isDaemon = true) {
            while (!server.isClosed) {
                val socket = try { server.accept() } catch (_: SocketException) { break }
                socket.use {
                    val reader = it.getInputStream().bufferedReader()
                    val lines = generateSequence { reader.readLine() }.takeWhile { s -> s.isNotEmpty() }.toList()
                    if (lines.isEmpty()) return@use // A guarded OkHttp retry may close before sending headers.
                    val size = lines.firstOrNull { s -> s.startsWith("Content-Length:", true) }?.substringAfter(':')?.trim()?.toInt() ?: 0
                    repeat(size) { reader.read() }
                    seen.add(lines.firstOrNull { s -> s.startsWith("Idempotency-Key:", true) }
                        ?.substringAfter(':')?.trim() ?: lines.first())
                    val first = seen.size == 1
                    if (first && change) active.set(false)
                    if (first && retry == Retry.Renewal) core.token = token + "2"
                    if (!first && retry == Retry.Renewal) renewed.set("Authorization: Bearer ${token}2" in lines)
                    val reply = if (!first) "200 OK" else when (retry) {
                        Retry.Core -> "503 Busy"
                        Retry.OkHttp -> "503 Busy\r\nRetry-After: 0"
                        Retry.Renewal, Retry.SessionCheck -> "401 Unauthorized"
                        Retry.Read, Retry.Acknowledged -> "200 OK"
                    }
                    it.getOutputStream().write("HTTP/1.1 $reply\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".toByteArray())
                }
            }
        }
        try {
            val result = runCatching {
                runBlocking {
                    check(active.get())
                    if (retry == Retry.Read) core.request("/api/control/missions/source", explicitBaseURL = base,
                        headers = mapOf("Idempotency-Key" to "child"), stillCurrent = current)
                    else core.request("/api/control/missions/source/fork", method = "POST", body = mapOf("id" to "child"),
                        headers = mapOf("Idempotency-Key" to "child"), explicitBaseURL = base,
                        explicitToken = if (withSession) token else null, stillCurrent = current)
                }
            }
            assertEquals(result.toString(), if (change) listOf("child") else listOf("child", "child"), seen.toList())
            if (change && retry != Retry.Acknowledged) {
                val error = result.exceptionOrNull()
                assertTrue(error is InterruptedIOException)
                assertFalse(OrbSendRetry.isCoreRestarting(checkNotNull(error)))
            } else result.getOrThrow()
            if (retry == Retry.Renewal && !change) assertTrue(renewed.get())
        } finally {
            server.close()
            worker.join(2000)
            if (withSession) {
                core.token = null
                core.baseURL = previousBase
                core.token = previousToken
            }
        }
    }

    @Test fun supersededAttemptCannotReviveAfterAnAccountSwitch() = exercise(Retry.Core, true, transient = true)
    @Test fun stale401DoesNotStartSessionRecovery() = exercise(Retry.SessionCheck, true)
    @Test fun staleReadCannotAdvanceTheJournal() = exercise(Retry.Read, true)
    @Test fun lateMutationRetainsTheAcknowledgement() = exercise(Retry.Acknowledged, true)
    @Test fun changedConversationStopsCoreRetry() = exercise(Retry.Core, true)
    @Test fun changedConversationStopsOkHttpRetry() = exercise(Retry.OkHttp, true)
    @Test fun changedConversationStopsRenewedRetry() = exercise(Retry.Renewal, true)
    @Test fun stableConversationAllowsOkHttpRetry() = exercise(Retry.OkHttp, false)
    @Test fun stableConversationKeepsTheSameForkIdentity() = exercise(Retry.Core, false)
    @Test fun stableConversationUsesRenewedSession() = exercise(Retry.Renewal, false)
}
