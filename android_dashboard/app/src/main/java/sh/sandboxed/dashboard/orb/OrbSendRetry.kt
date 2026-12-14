package sh.sandboxed.dashboard.orb

import java.io.IOException
import java.io.InterruptedIOException
import kotlinx.coroutines.delay

/** Abandon this owner's request, even if it is inside a restart retry loop. */
internal class OrbRequestSuperseded : InterruptedIOException("Conversation changed.")

/**
 * A follow-up must survive a Core restart (a deploy answers 502/503/504 for a
 * few seconds). Mirrors desktop `postWhileTurnRuns` / `isCoreRestarting` /
 * `plainErrorDetail` in `orb/src/api.ts`: re-post the same message (same
 * `client_message_id` and `Idempotency-Key`, so Core answers a repeat with the
 * first receipt) with backoff for about 30 s, then fail in plain words.
 * Pure logic (no Android types) so it is unit tested.
 */
object OrbSendRetry {
    val CORE_RESTART_RETRY_MS = listOf(500L, 1000L, 2000L, 3000L, 5000L)
    const val CORE_RESTART_GIVE_UP_MS = 30_000L
    const val RESTARTING_NOTICE = "Orb is restarting, retrying…"
    const val GAVE_UP = "Orb is restarting and did not answer in time. Delivery is unconfirmed. Your draft is kept."

    /**
     * Core is away (its proxy answers a gateway status with its own page or
     * nothing; the connection is refused or dropped) or still settling this
     * very message. Core's own 5xx (a refused remote dispatch, JSON body) is
     * an answer, not a restart.
     */
    fun isCoreRestarting(error: Throwable): Boolean = when (error) {
        is OrbError -> {
            val status = error.status
            val body = error.body.orEmpty()
            if (status == 409) body.contains("message_outcome_uncertain") || error.message.contains("message_outcome_uncertain")
            else status != null && OrbConnection.isFastRetryableStatus(status) && (body.isBlank() || isProxyPage(body))
        }
        is OrbRequestSuperseded -> false
        is IOException -> true
        else -> false
    }

    private val proxyPage = Regex("^\\s*<(?:!doctype|html|head|body|center|h1|title)\\b", RegexOption.IGNORE_CASE)
    private val proxyText = Regex(
        "cloudflare attempted to connect to the origin|\\berror code:\\s*52\\d\\b|bad gateway|service temporarily unavailable|gateway time-?out",
        RegexOption.IGNORE_CASE
    )
    private fun isProxyPage(text: String): Boolean =
        proxyPage.containsMatchIn(text) || proxyText.containsMatchIn(text)

    suspend fun <T> untilCoreAnswers(
        onRestarting: (Boolean) -> Unit = {},
        sleep: suspend (Long) -> Unit = { delay(it) },
        now: () -> Long = System::currentTimeMillis,
        op: suspend () -> T,
    ): T {
        var restartStarted: Long? = null
        var attempt = 0
        try {
            while (true) {
                try {
                    return op()
                } catch (error: Throwable) {
                    if (!isCoreRestarting(error)) throw error
                    val started = restartStarted ?: now().also { restartStarted = it }
                    if (now() - started >= CORE_RESTART_GIVE_UP_MS) throw OrbError(GAVE_UP, status = 503)
                    onRestarting(true)
                    sleep(CORE_RESTART_RETRY_MS[minOf(attempt++, CORE_RESTART_RETRY_MS.size - 1)])
                }
            }
        } finally {
            if (restartStarted != null) onRestarting(false)
        }
    }

    /** What a refusal says to a person: a proxy's HTML page is never shown as is. */
    fun plainErrorDetail(status: Int, text: String): String {
        if (!isProxyPage(text)) return text
        if (OrbConnection.isFastRetryableStatus(status)) return "Orb is restarting or unreachable. Please retry; your draft is kept."
        return "The server answered $status. Please retry; your draft is kept."
    }
}
