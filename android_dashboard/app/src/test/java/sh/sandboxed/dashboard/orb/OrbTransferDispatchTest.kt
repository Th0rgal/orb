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
    private enum class Retry { Core, OkHttp, Renewal }

    private fun exercise(retry: Retry, change: Boolean) {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val active = AtomicBoolean(true)
        val seen = CopyOnWriteArrayList<String>()
        val renewed = AtomicBoolean(false)
        val server = ServerSocket(0, 4, InetAddress.getByName("127.0.0.1"))
        val base = "http://127.0.0.1:${server.localPort}"
        val token = "orb-jwt-v2:test:admin:1:4102444800.fake"
        if (retry == Retry.Renewal) {
            core.baseURL = base
            core.token = token
        }
        val worker = thread(isDaemon = true) {
            while (!server.isClosed) {
                val socket = try { server.accept() } catch (_: SocketException) { break }
                socket.use {
                    val reader = it.getInputStream().bufferedReader()
                    val lines = generateSequence { reader.readLine() }.takeWhile { s -> s.isNotEmpty() }.toList()
                    val size = lines.first { s -> s.startsWith("Content-Length:", true) }.substringAfter(':').trim().toInt()
                    repeat(size) { reader.read() }
                    seen.add(lines.first { s -> s.startsWith("Idempotency-Key:", true) }.substringAfter(':').trim())
                    val first = seen.size == 1
                    if (first && change) active.set(false)
                    if (first && retry == Retry.Renewal) core.token = token + "2"
                    if (!first && retry == Retry.Renewal) renewed.set("Authorization: Bearer ${token}2" in lines)
                    val reply = if (!first) "200 OK" else when (retry) {
                        Retry.Core -> "503 Busy"
                        Retry.OkHttp -> "503 Busy\r\nRetry-After: 0"
                        Retry.Renewal -> "401 Unauthorized"
                    }
                    it.getOutputStream().write("HTTP/1.1 $reply\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".toByteArray())
                }
            }
        }
        try {
            val result = runCatching {
                runBlocking {
                    check(active.get())
                    core.request("/api/control/missions/source/fork", method = "POST", body = mapOf("id" to "child"),
                        headers = mapOf("Idempotency-Key" to "child"), explicitBaseURL = base,
                        explicitToken = if (retry == Retry.Renewal) token else null, stillCurrent = active::get)
                }
            }
            assertEquals(result.toString(), if (change) listOf("child") else listOf("child", "child"), seen.toList())
            if (change) assertTrue(result.exceptionOrNull() is InterruptedIOException)
            else result.getOrThrow()
            if (retry == Retry.Renewal && !change) assertTrue(renewed.get())
        } finally {
            server.close()
            worker.join(2000)
        }
    }

    @Test fun changedConversationStopsCoreRetry() = exercise(Retry.Core, true)
    @Test fun changedConversationStopsOkHttpRetry() = exercise(Retry.OkHttp, true)
    @Test fun changedConversationStopsRenewedRetry() = exercise(Retry.Renewal, true)
    @Test fun stableConversationAllowsOkHttpRetry() = exercise(Retry.OkHttp, false)
    @Test fun stableConversationKeepsTheSameForkIdentity() = exercise(Retry.Core, false)
    @Test fun stableConversationUsesRenewedSession() = exercise(Retry.Renewal, false)
}
