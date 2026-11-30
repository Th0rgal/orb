package sh.sandboxed.dashboard.orb

import android.content.Context

/** Small local preference used to keep the agent choice between new missions. */
object OrbComposerPreferences {
    private const val PREFS = "orb.composer"
    private const val LAST_BACKEND_PREFIX = "last_backend:"

    private fun key(baseURL: String): String = LAST_BACKEND_PREFIX + baseURL.trim().trimEnd('/')

    fun lastBackend(context: Context, baseURL: String): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(key(baseURL), "")
            .orEmpty()

    fun saveBackend(context: Context, baseURL: String, backend: String) {
        val value = backend.trim()
        if (value.isEmpty()) return
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(key(baseURL), value)
            .apply()
    }

    fun initialBackend(
        remembered: String,
        nativeBackends: List<String>,
        fallback: String = "claudecode"
    ): String {
        if (remembered.isNotBlank()) return remembered
        return nativeBackends.firstOrNull().orEmpty().ifBlank { fallback }
    }
}
