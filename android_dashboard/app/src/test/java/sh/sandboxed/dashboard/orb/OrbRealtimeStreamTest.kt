package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import md.th0rgal.scribe.realtime.ScribePcmSocket
import org.junit.Assert.*
import org.junit.Test

class OrbRealtimeStreamTest {
    private class Socket : ScribePcmSocket {
        val sent = mutableListOf<Pair<Int, Boolean>>()
        var cancelled = false
        override fun send(pcm: ByteArray, commit: Boolean): Boolean {
            sent.add(pcm.first().toInt() to commit)
            return !cancelled
        }
        override fun cancel() { cancelled = true }
    }

    @Test fun streamsBeforeStopAndWaitsForTheFinalCommit() = runBlocking {
        val socket = Socket()
        val previews = mutableListOf<String>()
        val stream = OrbRealtimeStream(previews::add, { _, _, _ -> socket }, 2000)
        stream.offerPcm(byteArrayOf(1, 0))
        stream.start("single-use", "fr")
        stream.offerPcm(byteArrayOf(2, 0))
        assertTrue(socket.sent.isEmpty())
        stream.ready()
        assertEquals(listOf(1 to false), socket.sent)
        stream.offerPcm(byteArrayOf(3, 0))
        stream.partial("bon")
        stream.partial("bonjour")
        assertEquals(listOf("bon", "bonjour"), previews)
        val result = async(start = CoroutineStart.UNDISPATCHED) { stream.finish() }
        assertEquals(listOf(1 to false, 2 to false, 3 to true), socket.sent)
        assertFalse(result.isCompleted)
        stream.committed("Bonjour.")
        assertEquals("Bonjour.", result.await())
        assertTrue(socket.cancelled)
        stream.partial("late")
        assertEquals("bonjour", previews.last())
    }

    @Test fun stopBeforeTokenFlushesBufferedMicrophoneReadsInOrder() = runBlocking {
        val socket = Socket()
        val stream = OrbRealtimeStream({}, { _, _, _ -> socket }, 2000)
        stream.offerPcm(byteArrayOf(1, 0))
        stream.offerPcm(byteArrayOf(2, 0))
        val result = async(start = CoroutineStart.UNDISPATCHED) { stream.finish() }
        stream.start("token", "en")
        stream.ready()
        stream.committed("done")
        assertEquals("done", result.await())
        assertEquals(listOf(1 to false, 2 to true), socket.sent)
    }

    @Test fun longDictationWaitsForEveryRequestedCommit() = runBlocking {
        val socket = Socket()
        val stream = OrbRealtimeStream({}, { _, _, _ -> socket }, 2000)
        stream.start("token", "auto")
        stream.ready()
        repeat(25) { stream.offerPcm(ByteArray(32_000)) }
        val result = async(start = CoroutineStart.UNDISPATCHED) { stream.finish() }
        assertEquals(2, socket.sent.count { it.second })
        stream.committed("first")
        assertFalse(result.isCompleted)
        stream.committed("second")
        assertEquals("first second", result.await())
    }

    @Test fun failureAndTimeoutReleaseSocketAndRequestFallback() = runBlocking {
        for (fail in listOf(false, true)) {
            val socket = Socket()
            val stream = OrbRealtimeStream({}, { _, _, _ -> socket }, 10)
            stream.start("token", "en")
            stream.offerPcm(byteArrayOf(1, 0))
            stream.ready()
            if (fail) stream.failed()
            assertNull(stream.finish())
            assertTrue(socket.cancelled)
        }
    }

    @Test fun startupOverflowAndCancellationDiscardPendingAudio() = runBlocking {
        for (overflow in listOf(false, true)) {
            val stream = OrbRealtimeStream({}, { _, _, _ -> error("Unexpected connection") }, 2000)
            if (overflow) stream.offerPcm(ByteArray(320_002)) else stream.cancel()
            stream.start("late-token", "en")
            assertNull(stream.finish())
        }
    }
}
