package sh.sandboxed.dashboard.orb

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

internal object OrbMissionRecovery {
    private const val QUOTA = "Waiting for Antigravity quota"

    fun localTime(raw: Any?): String? = runCatching {
        DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
            .withZone(ZoneId.systemDefault()).format(Instant.parse(raw as String))
    }.getOrNull()

    fun quota(row: OrbRow): String? {
        if (row.str("status", "state") !in listOf("awaiting_user", "waiting_user", "awaiting_wakeup", "completed", "waiting_background")) return null
        val items = OrbJSON.dictList(row.dict("continuation")?.get("items"))
        if (items.any { it["state"] == "error" }) return null
        val wait = items.firstOrNull {
            it["state"] == "scheduled" && it["trigger"] == "time" && (it["reason"] == QUOTA || (it["source"] == "antigravity-quota-wait" && row.str("terminal_reason") == "antigravity_quota_wait"))
        } ?: return null
        val time = localTime(wait["next_at"]) ?: return "$QUOTA · retry scheduled"
        return "$QUOTA · retry scheduled for $time"
    }

    fun interruption(row: OrbRow): String? {
        if (row.str("status", "state") !in listOf("failed", "interrupted", "blocked")) return null
        val reason = row.str("terminal_reason") ?: OrbJSON.str(row.dict("remote_job"), "terminal_reason")
            ?: OrbJSON.str(row.dict("execution"), "terminal_reason")
        return when (reason) {
            "provider_budget_exhausted" -> "Review the spending limit before resuming."
            "codex_exit_101" -> "Codex stopped unexpectedly. Review the last actions before resuming."
            "remote_auth_required", "remote_grok_auth_required" -> "Reconnect the provider account or repair the node’s Core credentials, then resume."
            "remote_configuration" -> "Check the node’s CLI, selected model and workspace before resuming."
            "remote_node_restarted" -> "Worker restarted. Review the last actions before resuming here."
            "remote_transport_error" -> "Check the connection, then resume."
            "remote_quota" -> "Check the provider’s reset time before resuming."
            "remote_provider_policy" -> "The provider blocked this response. Review the request before resuming."
            else -> null
        }
    }
}
