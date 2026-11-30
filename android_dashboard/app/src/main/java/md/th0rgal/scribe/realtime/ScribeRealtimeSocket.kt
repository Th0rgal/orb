package md.th0rgal.scribe.realtime

import java.util.Base64
import java.util.concurrent.TimeUnit
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject

interface ScribePcmSocket {
    fun send(pcm: ByteArray, commit: Boolean = false): Boolean
    fun cancel()
}

/** Shared ElevenLabs Scribe v2 wire protocol used by Scribe and Orb. */
class ScribeRealtimeSocket private constructor(private val socket: WebSocket, private val sampleRate: Int) : ScribePcmSocket {
    interface Listener {
        fun ready() {}
        fun partial(text: String)
        fun committed(text: String)
        fun failed()
    }

    override fun send(pcm: ByteArray, commit: Boolean): Boolean {
        val frame = JSONObject()
            .put("message_type", "input_audio_chunk")
            .put("sample_rate", sampleRate)
            .put("audio_base_64", Base64.getEncoder().encodeToString(pcm))
        if (commit) frame.put("commit", true)
        return socket.send(frame.toString())
    }

    override fun cancel() = socket.cancel()

    companion object {
        private val client = OkHttpClient.Builder()
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.SECONDS)
            .pingInterval(20, TimeUnit.SECONDS)
            .build()

        private fun url(sampleRate: Int) =
            "https://api.elevenlabs.io/v1/speech-to-text/realtime".toHttpUrl().newBuilder()
                .addQueryParameter("model_id", "scribe_v2_realtime")
                .addQueryParameter("audio_format", "pcm_$sampleRate")

        fun dictation(token: String, language: String, listener: Listener): ScribeRealtimeSocket {
            require(token.isNotBlank())
            val url = url(16_000)
                .addQueryParameter("token", token)
                .addQueryParameter("commit_strategy", "manual")
            if (language.isNotBlank() && !language.equals("auto", ignoreCase = true)) {
                url.addQueryParameter("language_code", language.substringBefore('-').substringBefore('_').lowercase())
            }
            return connect(Request.Builder().url(url.build()).build(), 16_000, listener)
        }

        fun meeting(apiKey: String, sampleRate: Int, silenceSeconds: Double, listener: Listener): ScribeRealtimeSocket {
            require(apiKey.isNotBlank())
            val url = url(sampleRate)
                .addQueryParameter("commit_strategy", "vad")
                .addQueryParameter("vad_silence_threshold_secs", silenceSeconds.toString())
                .build()
            return connect(Request.Builder().url(url).header("xi-api-key", apiKey).build(), sampleRate, listener)
        }

        private fun connect(request: Request, sampleRate: Int, listener: Listener): ScribeRealtimeSocket {
            val socket = client.newWebSocket(request, object : WebSocketListener() {
                override fun onMessage(webSocket: WebSocket, text: String) {
                    val event = try { JSONObject(text) } catch (_: org.json.JSONException) {
                        listener.failed()
                        return
                    }
                    when (event.optString("message_type")) {
                        "session_started" -> listener.ready()
                        "partial_transcript" -> listener.partial(event.optString("text").trim())
                        "committed_transcript" -> listener.committed(event.optString("text").trim())
                        else -> if (event.has("error")) listener.failed()
                    }
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(code, null)
                    listener.failed()
                }

                override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = listener.failed()
            })
            return ScribeRealtimeSocket(socket, sampleRate)
        }
    }
}
