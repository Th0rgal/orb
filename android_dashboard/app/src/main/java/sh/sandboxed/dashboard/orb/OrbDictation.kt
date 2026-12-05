package sh.sandboxed.dashboard.orb

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import java.util.Locale
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/** Dictation language, stored like iOS `orb.dictationLanguage`; empty = device language. */
object OrbDictationSettings {
    private const val PREFS = "orb.dictation"
    private const val KEY = "orb.dictationLanguage"
    private const val KEY_PREFER_ELEVENLABS = "orb.dictationPreferElevenLabs"
    private const val KEY_ARCHIVE_TO_SPARK = "orb.dictationArchiveToSpark"

    /** Languages accepted by `POST /api/voice/transcribe`. */
    val languages: List<Pair<String, String>> = listOf(
        "en" to "English", "fr" to "Français", "de" to "Deutsch", "es" to "Español",
        "it" to "Italiano", "pt" to "Português", "nl" to "Nederlands", "pl" to "Polski",
        "el" to "Ελληνικά", "ar" to "العربية", "ja" to "日本語", "zh" to "中文",
        "vi" to "Tiếng Việt", "ko" to "한국어"
    )

    private var prefs: SharedPreferences? = null
    var stored by mutableStateOf("")
        private set
    var preferElevenLabs by mutableStateOf(true)
        private set
    var archiveToSpark by mutableStateOf(true)
        private set

    fun init(context: Context) {
        if (prefs != null) return
        val p = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs = p
        stored = p.getString(KEY, "") ?: ""
        preferElevenLabs = p.getBoolean(KEY_PREFER_ELEVENLABS, true)
        archiveToSpark = p.getBoolean(KEY_ARCHIVE_TO_SPARK, true)
    }

    fun update(code: String) {
        stored = code
        prefs?.edit()?.putString(KEY, code)?.apply()
    }

    fun updatePreferElevenLabs(enabled: Boolean) {
        preferElevenLabs = enabled
        prefs?.edit()?.putBoolean(KEY_PREFER_ELEVENLABS, enabled)?.apply()
    }

    fun updateArchiveToSpark(enabled: Boolean) {
        archiveToSpark = enabled
        prefs?.edit()?.putBoolean(KEY_ARCHIVE_TO_SPARK, enabled)?.apply()
    }

    fun buildTranscribePath(
        language: String,
        preferElevenLabs: Boolean = this.preferElevenLabs,
        archiveToSpark: Boolean = this.archiveToSpark,
        encode: (String) -> String = { it }
    ): String {
        val provider = if (preferElevenLabs) "auto" else "spark"
        val archive = if (archiveToSpark) "1" else "0"
        return "/api/voice/transcribe?language=${encode(language)}&provider=$provider&archive=$archive"
    }

    val deviceLanguage: String
        get() {
            val code = Locale.getDefault().language
            return if (languages.any { it.first == code }) code else "en"
        }

    fun resolve(code: String = stored): String = if (languages.any { it.first == code }) code else deviceLanguage

    fun name(code: String): String = languages.firstOrNull { it.first == code }?.second ?: code
}

/** Records mono 16 kHz 16-bit PCM, the only format `/api/voice/transcribe` accepts. */
class OrbSparkRecorder(
    private val sourceFactory: () -> AudioSource? = ::createPlatformAudioSource,
    private val joinTimeoutMs: Long = JOIN_TIMEOUT_MS,
) {
    interface AudioSource {
        val bufferSize: Int
        fun startRecording()
        fun read(buffer: ByteArray, offset: Int, size: Int): Int
        fun stop()
        fun release()
    }

    internal class SessionState(
        val sessionGeneration: Long,
        val pcmBuffer: ByteArrayOutputStream,
        val running: AtomicBoolean,
        val workerThread: Thread,
        private val source: AudioSource,
    ) {
        val completed = AtomicBoolean(false)
        private val stopped = AtomicBoolean(false)
        private val released = AtomicBoolean(false)

        fun stopSourceOnce() {
            if (stopped.compareAndSet(false, true)) {
                runCatching { source.stop() }
            }
        }

        fun releaseSourceOnce() {
            stopSourceOnce()
            if (released.compareAndSet(false, true)) {
                runCatching { source.release() }
            }
        }
    }

    companion object {
        const val SAMPLE_RATE = 16_000
        const val MAX_SECONDS = 120
        const val MAX_BYTES = 4 * 1024 * 1024
        const val JOIN_TIMEOUT_MS = 1_500L

        @SuppressLint("MissingPermission")
        private fun createPlatformAudioSource(): AudioSource? {
            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuf <= 0) return null
            val record = runCatching {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2,
                )
            }.getOrNull() ?: return null
            if (record.state != AudioRecord.STATE_INITIALIZED) {
                record.release()
                return null
            }
            return object : AudioSource {
                override val bufferSize: Int = minBuf
                override fun startRecording() = record.startRecording()
                override fun read(buffer: ByteArray, offset: Int, size: Int): Int =
                    record.read(buffer, offset, size)
                override fun stop() = record.stop()
                override fun release() = record.release()
            }
        }
    }

    private val stateLock = Any()
    private val generationCounter = AtomicLong(0L)
    @Volatile private var activeSession: SessionState? = null

    val currentGeneration: Long
        get() = generationCounter.get()

    val elapsedSeconds: Int
        get() {
            val session = activeSession ?: return 0
            if (session.sessionGeneration != generationCounter.get()) return 0
            return synchronized(session.pcmBuffer) { session.pcmBuffer.size() / (SAMPLE_RATE * 2) }
        }

    fun isCurrentGeneration(generation: Long): Boolean =
        generation > 0L && generationCounter.get() == generation

    fun runIfCurrent(generation: Long, block: () -> Unit): Boolean {
        synchronized(stateLock) {
            if (!isCurrentGeneration(generation)) return false
        }
        block()
        return true
    }

    suspend fun transcribeSession(
        generation: Long,
        wav: ByteArray,
        transcribe: suspend (ByteArray) -> String,
        onResult: (String?) -> Unit,
    ): Boolean {
        if (!isCurrentGeneration(generation)) return false
        val text = try {
            transcribe(wav)
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            null
        }
        val shouldPublish = synchronized(stateLock) {
            isCurrentGeneration(generation)
        }
        if (!shouldPublish) return false
        onResult(text)
        return true
    }

    fun start(onPcmChunk: ((ByteArray) -> Unit)? = null): Boolean {
        val (previous, myGen) = synchronized(stateLock) {
            val prev = activeSession
            activeSession = null
            val next = generationCounter.incrementAndGet()
            prev to next
        }
        if (previous != null) {
            synchronized(previous.pcmBuffer) { previous.completed.set(true) }
            terminateSession(previous)
        }
        if (generationCounter.get() != myGen) {
            return false
        }

        val source = sourceFactory() ?: return false
        val minBuf = source.bufferSize
        if (minBuf <= 0 || generationCounter.get() != myGen) {
            runCatching { source.release() }
            return false
        }
        val startedOk = runCatching { source.startRecording() }.isSuccess
        if (!startedOk || generationCounter.get() != myGen) {
            runCatching { source.stop() }
            runCatching { source.release() }
            return false
        }

        val pcmBuffer = ByteArrayOutputStream()
        val running = AtomicBoolean(true)
        lateinit var session: SessionState
        val worker = Thread(
            {
                val buf = ByteArray(minBuf)
                val limit = minOf(MAX_SECONDS * SAMPLE_RATE * 2, MAX_BYTES - 44)
                try {
                    while (running.get() && generationCounter.get() == myGen) {
                        val n = runCatching { source.read(buf, 0, buf.size) }.getOrDefault(-1)
                        if (!running.get() || generationCounter.get() != myGen) break
                        if (n > 0) {
                            var written = 0
                            synchronized(pcmBuffer) {
                                if (!running.get() || generationCounter.get() != myGen || session.completed.get()) return@synchronized
                                val room = limit - pcmBuffer.size()
                                if (room <= 0) {
                                    running.set(false)
                                } else {
                                    written = minOf(n, room)
                                    pcmBuffer.write(buf, 0, written)
                                    if (pcmBuffer.size() >= limit) {
                                        running.set(false)
                                    }
                                }
                            }
                            if (written > 0 && onPcmChunk != null) {
                                runCatching { onPcmChunk(buf.copyOf(written)) }
                            }
                        } else if (n < 0) {
                            running.set(false)
                        }
                    }
                } finally {
                    session.completed.set(true)
                    session.releaseSourceOnce()
                }
            },
            "OrbSparkRecorder-$myGen",
        )
        session = SessionState(
            sessionGeneration = myGen,
            pcmBuffer = pcmBuffer,
            running = running,
            workerThread = worker,
            source = source,
        )
        val installed = synchronized(stateLock) {
            if (generationCounter.get() != myGen) {
                false
            } else {
                activeSession = session
                true
            }
        }
        if (!installed) {
            running.set(false)
            session.releaseSourceOnce()
            return false
        }
        worker.start()
        return true
    }

    /** Stops recording and returns a WAV file, or null when nothing was captured. */
    fun stop(): ByteArray? = stopSession()?.second

    fun stopSession(): Pair<Long, ByteArray>? {
        val session = synchronized(stateLock) {
            val cur = activeSession ?: return null
            if (cur.sessionGeneration != generationCounter.get()) {
                activeSession = null
                return null
            }
            activeSession = null
            cur
        }
        val joined = terminateSession(session)
        if (!isCurrentGeneration(session.sessionGeneration)) return null
        val data = synchronized(session.pcmBuffer) {
            session.completed.set(true)
            session.pcmBuffer.toByteArray()
        }
        if (!joined && session.workerThread.isAlive) {
            session.running.set(false)
        }
        if (data.isEmpty() || !isCurrentGeneration(session.sessionGeneration)) return null
        return session.sessionGeneration to wav(data)
    }

    fun cancel() {
        val session = synchronized(stateLock) {
            generationCounter.incrementAndGet()
            val cur = activeSession
            activeSession = null
            cur
        }
        if (session != null) {
            synchronized(session.pcmBuffer) { session.completed.set(true) }
            terminateSession(session)
        }
    }

    private fun terminateSession(session: SessionState): Boolean {
        session.running.set(false)
        session.stopSourceOnce()
        if (Thread.currentThread() !== session.workerThread) {
            runCatching { session.workerThread.join(joinTimeoutMs) }
        }
        if (!session.workerThread.isAlive) {
            session.releaseSourceOnce()
            return true
        }
        return false
    }

    private fun wav(data: ByteArray): ByteArray {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray()).putInt(36 + data.size).put("WAVE".toByteArray())
        header.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
            .putInt(SAMPLE_RATE).putInt(SAMPLE_RATE * 2).putShort(2).putShort(16)
        header.put("data".toByteArray()).putInt(data.size)
        return header.array() + data
    }
}

object OrbSparkTranscriber {
    /** `POST /api/voice/transcribe?language=` with raw WAV bytes; returns `text`. */
    suspend fun transcribe(core: OrbCore, wav: ByteArray, language: String): String = withContext(Dispatchers.IO) {
        if (wav.size > OrbSparkRecorder.MAX_BYTES) throw OrbError("Recording is too long.")
        val client = core.httpClient.newBuilder()
            .callTimeout(100, TimeUnit.SECONDS)
            .readTimeout(100, TimeUnit.SECONDS)
            .build()
        val path = OrbDictationSettings.buildTranscribePath(
            language = language,
            preferElevenLabs = OrbDictationSettings.preferElevenLabs,
            archiveToSpark = OrbDictationSettings.archiveToSpark,
            encode = core::encodeComponent
        )
        val req = Request.Builder()
            .url(core.makeURL(path))
            .post(wav.toRequestBody("audio/wav".toMediaType()))
            .header("Accept", "application/json")
            .apply { core.token?.trim()?.takeIf { it.isNotEmpty() }?.let { header("Authorization", "Bearer $it") } }
            .build()
        client.newCall(req).execute().use { resp ->
            val bytes = resp.body?.bytes() ?: ByteArray(0)
            val dict = OrbJSON.dict(OrbJSON.parse(bytes))
            if (!resp.isSuccessful) {
                throw OrbError(OrbJSON.str(dict, "error", "message") ?: "Transcription failed (HTTP ${resp.code})", resp.code)
            }
            OrbJSON.rawStr(dict, "text")?.trim().orEmpty()
        }
    }
}

class OrbComposerDraftStore(initialMissionId: String? = null) {
    private val drafts = mutableMapOf<String, String>()
    var activeMissionId: String? = initialMissionId
        private set

    private fun key(missionId: String?): String = missionId ?: "new"

    fun syncMission(
        nextMissionId: String?,
        currentInput: String,
        adoptedNewMissionId: String? = null,
    ): String {
        if (activeMissionId == nextMissionId) {
            return currentInput
        }
        val prevId = activeMissionId
        activeMissionId = nextMissionId
        if (prevId == null && nextMissionId != null && nextMissionId == adoptedNewMissionId) {
            drafts.remove("new")
            drafts[nextMissionId] = currentInput
            return currentInput
        }
        drafts[key(prevId)] = currentInput
        return drafts[key(nextMissionId)].orEmpty()
    }
}

interface OrbRealtimeStreamHandle {
    fun sendPcm(pcm: ByteArray, commit: Boolean = false): Boolean
    fun close()
}

/** Pure-Kotlin accumulator for ElevenLabs Scribe v2 Realtime partial + committed transcripts. */
class OrbRealtimeTranscriptAccumulator {
    private val committed = mutableListOf<String>()
    private var partial: String = ""

    @Synchronized fun reset() {
        committed.clear()
        partial = ""
    }

    @Synchronized fun onPartial(text: String): String {
        partial = text.trim()
        return fullText()
    }

    @Synchronized fun onCommitted(text: String): String {
        val clean = text.trim()
        if (clean.isNotEmpty()) committed.add(clean)
        partial = ""
        return fullText()
    }

    @Synchronized fun fullText(): String {
        val parts = mutableListOf<String>()
        parts.addAll(committed)
        if (partial.isNotEmpty()) parts.add(partial)
        return parts.joinToString(" ").trim()
    }

    companion object {
        fun composeDraft(baseDraft: String, liveTranscript: String): String {
            val live = liveTranscript.trim()
            if (live.isEmpty()) return baseDraft
            return if (baseDraft.trim().isEmpty()) live else "${baseDraft.trimEnd()} $live"
        }
    }
}

object OrbElevenLabsRealtimeClient {
    private val wsClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.SECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .build()
    }

    private val ERROR_TYPES = setOf(
        "error", "auth_error", "quota_exceeded", "rate_limited",
        "input_error", "transcriber_error", "queue_overflow",
        "session_time_limit_exceeded", "chunk_size_exceeded"
    )

    suspend fun fetchRealtimeToken(core: OrbCore): String? = withContext(Dispatchers.IO) {
        runCatching {
            val req = Request.Builder()
                .url(core.makeURL("/api/voice/realtime-token"))
                .post(ByteArray(0).toRequestBody("application/json".toMediaType()))
                .header("Accept", "application/json")
                .apply { core.token?.trim()?.takeIf { it.isNotEmpty() }?.let { header("Authorization", "Bearer $it") } }
                .build()
            core.httpClient.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@runCatching null
                val bytes = resp.body?.bytes() ?: return@runCatching null
                val dict = OrbJSON.dict(OrbJSON.parse(bytes))
                OrbJSON.str(dict, "token")?.takeIf { it.isNotBlank() }
            }
        }.getOrNull()
    }

    suspend fun archiveToSpark(core: OrbCore, wav: ByteArray, language: String, transcript: String) = withContext(Dispatchers.IO) {
        if (wav.isEmpty() || wav.size > OrbSparkRecorder.MAX_BYTES) return@withContext
        runCatching {
            val trimmed = transcript.trim().take(1800)
            val path = "/api/voice/archive?language=${core.encodeComponent(language)}&transcript=${core.encodeComponent(trimmed)}"
            val req = Request.Builder()
                .url(core.makeURL(path))
                .post(wav.toRequestBody("audio/wav".toMediaType()))
                .header("Accept", "application/json")
                .apply { core.token?.trim()?.takeIf { it.isNotEmpty() }?.let { header("Authorization", "Bearer $it") } }
                .build()
            core.httpClient.newCall(req).execute().close()
        }
    }

    fun openSocket(
        token: String,
        language: String,
        onReady: () -> Unit,
        onPartial: (String) -> Unit,
        onCommitted: (String) -> Unit,
        onFailed: (String) -> Unit,
    ): OrbRealtimeStreamHandle {
        val builder = "https://api.elevenlabs.io/v1/speech-to-text/realtime".toHttpUrl().newBuilder()
            .addQueryParameter("model_id", "scribe_v2_realtime")
            .addQueryParameter("audio_format", "pcm_${OrbSparkRecorder.SAMPLE_RATE}")
            .addQueryParameter("token", token)
            .addQueryParameter("commit_strategy", "vad")
            .addQueryParameter("vad_silence_threshold_secs", "1.2")
        val cleanLang = language.trim().substringBefore('-').substringBefore('_').lowercase()
        if (cleanLang.isNotEmpty() && cleanLang != "auto") {
            builder.addQueryParameter("language_code", cleanLang)
        }
        val req = Request.Builder().url(builder.build()).build()
        val ws = wsClient.newWebSocket(req, object : WebSocketListener() {
            override fun onMessage(webSocket: WebSocket, text: String) {
                val root = runCatching { JSONObject(text) }.getOrNull() ?: return
                val msgType = root.optString("message_type")
                when (msgType) {
                    "session_started" -> onReady()
                    "partial_transcript" -> onPartial(root.optString("text").trim())
                    "committed_transcript", "committed_transcript_with_timestamps" ->
                        onCommitted(root.optString("text").trim())
                    else -> {
                        if (msgType in ERROR_TYPES || root.has("error")) {
                            val errMsg = root.optString("error").ifBlank { root.optString("message", msgType) }
                            if (msgType != "insufficient_audio_activity" && msgType != "commit_throttled") {
                                onFailed("$msgType: $errMsg")
                            }
                        }
                    }
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(code, null)
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                onFailed(t.message ?: t.javaClass.simpleName)
            }
        })
        return object : OrbRealtimeStreamHandle {
            override fun sendPcm(pcm: ByteArray, commit: Boolean): Boolean {
                val frame = JSONObject()
                    .put("message_type", "input_audio_chunk")
                    .put("sample_rate", OrbSparkRecorder.SAMPLE_RATE)
                    .put("audio_base_64", Base64.getEncoder().encodeToString(pcm))
                if (commit) frame.put("commit", true)
                return ws.send(frame.toString())
            }

            override fun close() {
                runCatching { ws.close(1000, "done") }
                runCatching { ws.cancel() }
            }
        }
    }
}

class OrbSparkDictationSessionCoordinator(
    val recorder: OrbSparkRecorder = OrbSparkRecorder(),
    private val isSparkAvailable: () -> Boolean = { true },
    private val transcribeWav: suspend (ByteArray) -> String,
    private val onPhaseChange: (OrbAndroidDictationPhase) -> Unit,
    private val onAppendTranscript: (String) -> Unit,
    private val onFallbackSystemSpeech: () -> Unit,
    private val onError: (String?) -> Unit = {},
    private val openRealtime: (suspend (
        language: String,
        onReady: () -> Unit,
        onPartial: (String) -> Unit,
        onCommitted: (String) -> Unit,
        onFailed: (String) -> Unit
    ) -> OrbRealtimeStreamHandle?)? = null,
    private val archiveRealtime: (suspend (wav: ByteArray, language: String, transcript: String) -> Unit)? = null,
    private val onLiveTranscriptChange: ((String) -> Unit)? = null,
    private val onCancelRestoreDraft: (() -> Unit)? = null,
) {
    companion object {
        const val MIC_FAILURE_MESSAGE = "Could not start the microphone. Please try again."
        private const val MAX_PRECONNECT_BYTES = 64 * 1024
    }

    private val coordinatorLock = Any()
    private val coordinatorGeneration = AtomicLong(0L)
    private val transcribeJobRef = AtomicReference<Job?>(null)
    private val realtimeConnectJobRef = AtomicReference<Job?>(null)
    private val realtimeHandleRef = AtomicReference<OrbRealtimeStreamHandle?>(null)
    private val realtimeReady = AtomicBoolean(false)
    private val preConnectLock = Any()
    private val preConnectChunks = mutableListOf<ByteArray>()
    private var preConnectBytes = 0
    private val accumulator = OrbRealtimeTranscriptAccumulator()
    @Volatile private var activeLanguage: String = "en"

    val currentCoordinatorGeneration: Long
        get() = coordinatorGeneration.get()

    val activeTranscribeJob: Job?
        get() = transcribeJobRef.get()

    fun isCurrentCoordinatorGeneration(generation: Long): Boolean =
        generation > 0L && coordinatorGeneration.get() == generation

    fun cancelActiveTranscription() {
        transcribeJobRef.getAndSet(null)?.cancel()
    }

    private fun teardownRealtime() {
        realtimeConnectJobRef.getAndSet(null)?.cancel()
        realtimeReady.set(false)
        realtimeHandleRef.getAndSet(null)?.close()
        synchronized(preConnectLock) {
            preConnectChunks.clear()
            preConnectBytes = 0
        }
    }

    private fun runIfSessionCurrent(recorderGeneration: Long, sessionGeneration: Long, block: () -> Unit): Boolean {
        synchronized(coordinatorLock) {
            if (!isCurrentCoordinatorGeneration(sessionGeneration) || !recorder.isCurrentGeneration(recorderGeneration)) {
                return false
            }
        }
        return recorder.runIfCurrent(recorderGeneration) {
            if (isCurrentCoordinatorGeneration(sessionGeneration)) {
                block()
            }
        }
    }

    fun startRecording(scope: CoroutineScope? = null, language: String = OrbDictationSettings.resolve()): Boolean {
        val mySessionGen = synchronized(coordinatorLock) {
            coordinatorGeneration.incrementAndGet()
        }
        cancelActiveTranscription()
        teardownRealtime()
        accumulator.reset()
        activeLanguage = language
        onLiveTranscriptChange?.invoke("")
        if (!isSparkAvailable()) {
            synchronized(coordinatorLock) {
                if (!isCurrentCoordinatorGeneration(mySessionGen)) return false
            }
            onError(null)
            onFallbackSystemSpeech()
            return false
        }
        val useRealtime = scope != null && openRealtime != null && OrbDictationSettings.preferElevenLabs
        val startedGenBefore = recorder.currentGeneration
        val chunkHandler: ((ByteArray) -> Unit)? = if (useRealtime) {
            { chunk ->
                if (isCurrentCoordinatorGeneration(mySessionGen)) {
                    val handle = realtimeHandleRef.get()
                    if (handle != null && realtimeReady.get()) {
                        handle.sendPcm(chunk, commit = false)
                    } else {
                        synchronized(preConnectLock) {
                            if (preConnectBytes + chunk.size <= MAX_PRECONNECT_BYTES) {
                                preConnectChunks.add(chunk)
                                preConnectBytes += chunk.size
                            }
                        }
                    }
                }
            }
        } else null
        if (!recorder.start(onPcmChunk = chunkHandler)) {
            val failedGen = recorder.currentGeneration
            if (failedGen > startedGenBefore) {
                runIfSessionCurrent(failedGen, mySessionGen) {
                    onError(MIC_FAILURE_MESSAGE)
                    onPhaseChange(OrbAndroidDictationPhase.Failed)
                }
            }
            return false
        }
        val startedGen = recorder.currentGeneration
        val activated = runIfSessionCurrent(startedGen, mySessionGen) {
            onError(null)
            onPhaseChange(OrbAndroidDictationPhase.Recording)
        }
        if (!activated) {
            recorder.cancel()
            return false
        }
        if (useRealtime && scope != null && openRealtime != null) {
            val connectJob = scope.launch(Dispatchers.IO) {
                val handle = runCatching {
                    openRealtime.invoke(
                        language,
                        {
                            if (!isCurrentCoordinatorGeneration(mySessionGen)) return@invoke
                            realtimeReady.set(true)
                            val activeHandle = realtimeHandleRef.get() ?: return@invoke
                            val buffered = synchronized(preConnectLock) {
                                val copy = preConnectChunks.toList()
                                preConnectChunks.clear()
                                preConnectBytes = 0
                                copy
                            }
                            for (c in buffered) {
                                activeHandle.sendPcm(c, commit = false)
                            }
                        },
                        { partial ->
                            if (!isCurrentCoordinatorGeneration(mySessionGen)) return@invoke
                            val combined = accumulator.onPartial(partial)
                            scope.launch(Dispatchers.Main) {
                                if (isCurrentCoordinatorGeneration(mySessionGen)) {
                                    onLiveTranscriptChange?.invoke(combined)
                                }
                            }
                        },
                        { committed ->
                            if (!isCurrentCoordinatorGeneration(mySessionGen)) return@invoke
                            val combined = accumulator.onCommitted(committed)
                            scope.launch(Dispatchers.Main) {
                                if (isCurrentCoordinatorGeneration(mySessionGen)) {
                                    onLiveTranscriptChange?.invoke(combined)
                                }
                            }
                        },
                        { _ ->
                            // On realtime error, silently close socket; full WAV stays buffered for batch fallback on finish.
                            realtimeReady.set(false)
                            realtimeHandleRef.getAndSet(null)?.close()
                        }
                    )
                }.getOrNull()
                if (!isCurrentCoordinatorGeneration(mySessionGen)) {
                    handle?.close()
                } else if (handle != null) {
                    realtimeHandleRef.set(handle)
                }
            }
            realtimeConnectJobRef.set(connectJob)
        }
        return true
    }

    fun finishRecording(scope: CoroutineScope) {
        val sessionGen = coordinatorGeneration.get()
        if (sessionGen <= 0L) return
        val genAtStop = recorder.currentGeneration
        val streamedText = accumulator.fullText().trim()
        val hadLiveStream = streamedText.isNotEmpty()
        realtimeHandleRef.get()?.let { h ->
            if (realtimeReady.get()) runCatching { h.sendPcm(ByteArray(0), commit = true) }
        }
        teardownRealtime()
        val session = recorder.stopSession()
        if (hadLiveStream) {
            // Realtime text is already live in the composer — finish immediately with zero submit wait!
            runIfSessionCurrent(genAtStop, sessionGen) {
                onError(null)
                onLiveTranscriptChange?.invoke("")
                onPhaseChange(OrbAndroidDictationPhase.Idle)
            }
            val wavBytes = session?.second
            if (wavBytes != null && OrbDictationSettings.archiveToSpark && archiveRealtime != null) {
                val lang = activeLanguage
                scope.launch(Dispatchers.IO) {
                    runCatching { archiveRealtime.invoke(wavBytes, lang, streamedText) }
                }
            }
            return
        }
        if (session == null) {
            runIfSessionCurrent(genAtStop, sessionGen) {
                onError(null)
                onLiveTranscriptChange?.invoke("")
                onPhaseChange(OrbAndroidDictationPhase.Idle)
            }
            return
        }
        val (generation, wavBytes) = session
        if (!runIfSessionCurrent(generation, sessionGen) {
                onError(null)
                onPhaseChange(OrbAndroidDictationPhase.Transcribing)
            }
        ) {
            return
        }
        cancelActiveTranscription()
        val launched = scope.launch(start = CoroutineStart.LAZY) {
            recorder.transcribeSession(
                generation = generation,
                wav = wavBytes,
                transcribe = transcribeWav,
                onResult = { text ->
                    runIfSessionCurrent(generation, sessionGen) {
                        val trimmed = text?.trim().orEmpty()
                        if (trimmed.isNotEmpty()) {
                            onError(null)
                            onAppendTranscript(trimmed)
                            onPhaseChange(OrbAndroidDictationPhase.Idle)
                        } else {
                            onError(null)
                            onFallbackSystemSpeech()
                        }
                    }
                },
            )
        }
        launched.invokeOnCompletion {
            transcribeJobRef.compareAndSet(launched, null)
        }
        transcribeJobRef.set(launched)
        if (!isCurrentCoordinatorGeneration(sessionGen) || !recorder.isCurrentGeneration(generation)) {
            transcribeJobRef.compareAndSet(launched, null)
            launched.cancel()
            return
        }
        launched.start()
        if (!isCurrentCoordinatorGeneration(sessionGen) || !recorder.isCurrentGeneration(generation)) {
            transcribeJobRef.compareAndSet(launched, null)
            launched.cancel()
        }
    }

    fun cancel(resetPhase: Boolean = true) {
        synchronized(coordinatorLock) {
            coordinatorGeneration.incrementAndGet()
        }
        cancelActiveTranscription()
        teardownRealtime()
        val hadStream = accumulator.fullText().isNotEmpty()
        accumulator.reset()
        recorder.cancel()
        onLiveTranscriptChange?.invoke("")
        if (hadStream && resetPhase) {
            onCancelRestoreDraft?.invoke()
        }
        onError(null)
        if (resetPhase) {
            onPhaseChange(OrbAndroidDictationPhase.Idle)
        }
    }
}
