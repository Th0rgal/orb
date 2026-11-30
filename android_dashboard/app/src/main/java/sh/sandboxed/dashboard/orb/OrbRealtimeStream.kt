package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import md.th0rgal.scribe.realtime.ScribePcmSocket
import md.th0rgal.scribe.realtime.ScribeRealtimeSocket

/** One mic gesture. Callbacks from the microphone, socket and UI may race. */
class OrbRealtimeStream internal constructor(
    private val onPreview: (String) -> Unit,
    private val connect: (String, String, ScribeRealtimeSocket.Listener) -> ScribePcmSocket,
    private val finalTimeoutMs: Long,
    private val onUnavailable: () -> Unit = {},
) : ScribeRealtimeSocket.Listener {
    constructor(onPreview: (String) -> Unit) : this(onPreview, {})

    constructor(onPreview: (String) -> Unit, onUnavailable: () -> Unit) : this(onPreview, { token, language, listener ->
        ScribeRealtimeSocket.dictation(token, language, listener)
    }, 5_000L, onUnavailable)

    // Bound queued audio during token/handshake latency. Orb retains the whole
    // WAV independently, so overflow can fall back without dropping words.
    private val pending = ArrayDeque<ByteArray>()
    private var queuedBytes = 0
    private var socket: ScribePcmSocket? = null
    private var ready = false
    private var finishing = false
    private var sentFinal = false
    private var segmentBytes = 0
    private var awaitingCommits = 0
    private val segments = mutableListOf<String>()
    private val result = CompletableDeferred<String?>()

    @Synchronized fun start(token: String, language: String) {
        if (result.isCompleted || socket != null) return
        try {
            val opened = connect(token, language, this)
            if (result.isCompleted) opened.cancel() else {
                socket = opened
                drain()
            }
        } catch (_: Exception) {
            failed()
        }
    }

    @Synchronized fun offerPcm(bytes: ByteArray) {
        if (result.isCompleted || finishing || bytes.isEmpty()) return
        if (bytes.size > STARTUP_LIMIT - queuedBytes) {
            failed()
            return
        }
        pending.addLast(bytes.copyOf())
        queuedBytes += bytes.size
        drain()
    }

    @Synchronized override fun ready() {
        ready = true
        drain()
    }

    // Hold one microphone read so the final commit contains actual audio.
    // Earlier reads go onto the wire as the microphone produces them.
    private fun drain() {
        val channel = socket ?: return
        if (!ready || result.isCompleted) return
        while (pending.size > 1 || (finishing && pending.isNotEmpty())) {
            val pcm = pending.removeFirst()
            queuedBytes -= pcm.size
            segmentBytes += pcm.size
            val last = finishing && pending.isEmpty()
            // Manual sessions auto-commit after ~36s. Commit every 24s so
            // every acknowledgement maps to one of our ordered requests.
            val commit = last || segmentBytes >= SEGMENT_BYTES
            if (commit) {
                segmentBytes = 0
                awaitingCommits++
            }
            if (last) sentFinal = true
            if (!channel.send(pcm, commit)) {
                failed()
                return
            }
        }
    }

    @Synchronized override fun partial(text: String) {
        if (!result.isCompleted && text.isNotBlank()) onPreview((segments + text).joinToString(" "))
    }

    @Synchronized override fun committed(text: String) {
        if (result.isCompleted) return
        if (text.isNotBlank()) segments.add(text)
        if (awaitingCommits > 0) awaitingCommits--
        val transcript = segments.joinToString(" ")
        if (sentFinal && awaitingCommits == 0) complete(transcript) else onPreview(transcript)
    }

    suspend fun finish(): String? {
        synchronized(this) {
            finishing = true
            if (pending.isEmpty() && !sentFinal) complete(null) else drain()
        }
        return try {
            withTimeoutOrNull(finalTimeoutMs) { result.await() }.also { if (it == null) failed() }
        } finally {
            cancel()
        }
    }

    @Synchronized override fun failed() {
        if (!result.isCompleted) {
            complete(null)
            onPreview("")
            onUnavailable()
        }
    }

    @Synchronized fun cancel() = complete(null)

    private fun complete(transcript: String?) {
        if (!result.complete(transcript)) return
        pending.clear()
        queuedBytes = 0
        socket?.cancel()
        socket = null
    }

    private companion object {
        const val STARTUP_LIMIT = 10 * 16_000 * 2
        const val SEGMENT_BYTES = 24 * 16_000 * 2
    }
}
