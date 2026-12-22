package sh.sandboxed.dashboard.orb

/** Lossless transport envelope, not a capability declaration or completion verdict. */
object OrbRemoteGoal {
    fun event(value: Map<String, Any?>): Map<String, Any?>? {
        val type = value["type"] as? String ?: return null
        if (type != "goal_status" && type != "goal_iteration") return null
        val data = value["data"] as? Map<*, *> ?: return null
        if (data.keys.any { it !is String }) return null
        return mapOf("type" to type, "data" to data.toMap())
    }

    data class Projection(val phase: String, val objective: String, val iteration: Int, val detail: String? = null)

    const val UNSUPPORTED = "Goal mode is unavailable for this remote harness because it cannot continue the objective safely. Choose OpenCode or send a standard turn."

    fun phase(status: String?, reason: String?, hasPendingWork: Boolean = false): String = when {
        reason == "remote_goal_complete" -> "complete"
        reason == "remote_goal_stopped" || status == "cancelled" || status == "canceled" -> "stopped"
        status == "paused" -> "paused"
        status == "active" || status == "pending" || status == "waiting_background" || status == "awaiting_wakeup" ||
            reason == "remote_goal_continuation" || reason == "awaiting_wakeup" -> "active"
        hasPendingWork &&
            reason != "remote_goal_budget_limited" &&
            reason != "remote_goal_blocked" &&
            status != "failed" &&
            status != "interrupted" &&
            status != "not_feasible" &&
            status != "blocked" -> "active"
        else -> "blocked"
    }

    fun hasPendingWork(raw: Map<*, *>?): Boolean {
        if (raw == null) return false
        val children = (raw["live_children_count"] as? Number)?.toInt() ?: 0
        if (children > 0) return true
        val cont = raw["continuation"] as? Map<*, *> ?: return false
        val count = (cont["count"] as? Number)?.toInt() ?: 0
        if (count > 0) return true
        val items = cont["items"] as? List<*>
        return !items.isNullOrEmpty()
    }

    fun label(phase: String, iteration: Int): String = when {
        phase != "active" -> "Goal $phase"
        iteration > 0 -> "Goal in progress · iteration $iteration"
        else -> "Goal in progress"
    }

    fun displayLabel(phase: String, row: OrbRow): String {
        val status = row.str("status", "state")
        val reason = row.str("terminal_reason") ?: OrbJSON.str(row.dict("execution"), "terminal_reason")
        return when {
            phase == "active" && (status == "awaiting_wakeup" || reason == "awaiting_wakeup") -> "Goal waiting for scheduled wakeup"
            phase == "active" && status == "waiting_background" -> "Goal waiting for background work"
            else -> label(phase, row.int("goal_iteration") ?: 0)
        }
    }

    fun supports(fleet: Map<String, Any?>, backend: String): Boolean =
        ((fleet["remote_launch"] as? Map<*, *>)?.get("goal_harnesses") as? List<*>)?.contains(backend) == true
    const val COMPLETION_MARKER = "<!-- GOAL_COMPLETE -->"
    private val FENCE_LINE = Regex("^\\s*(`{3,}|~{3,})(.*)$")

    /** Same standalone final-line and Markdown fence boundaries as `confirmedGoalAnswer` in `orb/src/remoteGoal.ts`. */
    fun confirmedGoalAnswer(raw: String): String? {
        val lines = raw.trimEnd().split(Regex("\\r?\\n")).toMutableList()
        if (lines.isEmpty() || lines.removeAt(lines.lastIndex) != COMPLETION_MARKER) return null
        var fence = ""
        for (line in lines) {
            val m = FENCE_LINE.matchEntire(line) ?: continue
            val delimiter = m.groupValues[1]
            val tail = m.groupValues[2]
            if (fence.isEmpty()) {
                if (!delimiter.startsWith("`") || !tail.contains('`')) fence = delimiter
            } else if (delimiter.startsWith(fence) && tail.trim().isEmpty()) {
                fence = ""
            }
        }
        if (fence.isNotEmpty()) return null
        val markerStart = raw.lastIndexOf(COMPLETION_MARKER)
        return raw.substring(0, markerStart).removeSuffix("\n").removeSuffix("\r")
    }

    fun apply(previous: Projection, value: Map<String, Any?>): Projection {
        val envelope = event(value) ?: return previous
        val data = envelope["data"] as? Map<*, *> ?: return previous
        val status = data["status"] as? String
        val phase = when {
            previous.phase == "complete" && status == "active" -> previous.phase
            previous.phase == "stopped" && status == "active" -> previous.phase
            status in setOf("active", "complete", "stopped", "paused", "blocked") -> status!!
            else -> previous.phase
        }
        return Projection(phase, data["objective"] as? String ?: previous.objective, (data["iteration"] as? Number)?.toInt() ?: previous.iteration, data["summary"] as? String ?: previous.detail)
    }
}

/** Core supplies this owner-scoped reason on the selected fleet row. */
object OrbNativeLaunch {
    fun warning(fleet: OrbDict, nodeID: String): String? {
        val rows = fleet["nodes"] as? List<*> ?: return null
        val node = rows.filterIsInstance<Map<*, *>>().firstOrNull { it["id"] == nodeID }
        return when (node?.get("launch_block")) {
            "native_owner_executor_unavailable" ->
                "The isolated workspace executor for this enrolled Antigravity account is unavailable. Choose another machine to start a mission."
            "native_owner_enrollment_required" ->
                "This node needs an enabled Antigravity account. Check its enrollment in provider settings or choose another machine."
            else -> null
        }
    }

    suspend fun require(nodeID: String, goalBackend: String?, loadFleet: suspend () -> OrbDict) {
        if (nodeID.isEmpty() || nodeID == "core" || (goalBackend == null && OrbManagedMachines.isAutoManagedTarget(nodeID))) return
        val fleet = loadFleet()
        warning(fleet, nodeID)?.let { throw OrbError(it) }
        if (goalBackend != null && !OrbRemoteGoal.supports(fleet, goalBackend)) throw OrbError(OrbRemoteGoal.UNSUPPORTED)
    }
}
