package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.delay

object OrbHarnessTransfer {
    fun sourceStopped(mission: Map<String, Any?>): Boolean =
        mission["status"] in setOf("awaiting_user", "blocked", "paused", "interrupted", "failed", "completed", "cancelled", "acknowledged") &&
            OrbJSON.dict(mission["execution"])?.get("state") != "running" &&
            OrbJSON.dict(mission["remote_job"])?.get("node_state") !in setOf("queued", "running")

    suspend fun stopSource(core: OrbCore, base: String) {
        val current = OrbJSON.dict(core.request(base))
        if (current != null && sourceStopped(current)) return
        val cancelSuffix = if ((current?.get("backend") as? String)?.startsWith("cloud_") == true) "/cloud/cancel" else "/cancel"
        core.request("$base$cancelSuffix", method = "POST")
        repeat(20) {
            val polled = OrbJSON.dict(core.request(base))
            if (polled != null && sourceStopped(polled)) return
            delay(500)
        }
        throw OrbError("The original agent has not stopped yet. Wait and retry the transfer.")
    }

    /**
     * What Core says is still running when it refuses to archive a conversation (`409 mission_running`),
     * or null for any other answer. Same as desktop `transferArchiveRefusal`; cases in
     * shared/orb-spec/fixtures/transfer-archive-refusal.json.
     */
    fun transferArchiveRefusal(status: Int?, detail: String?): String? {
        if (status != 409) return null
        val body = OrbJSON.dict(OrbJSON.parse(detail ?: "")) ?: return null
        if (body["error"] != "mission_running") return null
        val source = body["source_blocking"] == true
        val children = ((body["blocking_count"] as? Number)?.toInt() ?: 0) - (if (source) 1 else 0)
        val childText = if (children == 1) "1 child mission" else "$children child missions"
        return when {
            source && children > 0 -> "The original conversation and $childText are still running."
            source -> "The original conversation is still running."
            children > 0 -> "$childText of the original conversation ${if (children == 1) "is" else "are"} still running."
            else -> "The original conversation or one of its child missions is still running."
        }
    }

    /**
     * Archives the conversation a transfer replaced, naming the fork that replaces it so Core hands
     * it the live child missions and wake-ups (docs/specs/harness-transfer-archive.md). A child's
     * completion or a reminder can wake the source between the stop and the archive: stop it again
     * and retry once.
     */
    suspend fun archiveReplacedSource(core: OrbCore, base: String, successorId: String) {
        val body = mutableMapOf<String, Any?>("status" to "acknowledged")
        if (successorId.isNotEmpty()) body["successor_mission_id"] = successorId
        try {
            core.request("$base/status", method = "POST", body = body)
        } catch (e: OrbError) {
            if (transferArchiveRefusal(e.status, e.body) == null) throw e
            stopSource(core, base)
            core.request("$base/status", method = "POST", body = body)
        }
    }
}

/** Structured historical context, matching desktop forkContext.ts and iOS OrbForkContext. */
object OrbForkContext {
    data class Entry(val role: String, val content: String)
    data class Context(val messages: List<Entry>, val request: String?)
    fun parse(text: String): Context? {
        val preambles = listOf("Continue the work from this conversation in a fresh native session.", "The user edited a message in this conversation and sent it again.", "This conversation's native session could not be resumed, so it continues in a fresh session.")
        if (preambles.none { text.startsWith(it) }) return null
        val open = "\n<fork_context>\n"
        val close = "\n</fork_context>"
        val start = text.indexOf(open).takeIf { it >= 0 }?.plus(open.length) ?: return null
        val end = text.indexOf(close, start).takeIf { it >= 0 } ?: return null
        val rest = text.substring(end + close.length)
        val marker = "\n\nCurrent request:\n"
        if (rest.isNotEmpty() && !rest.startsWith(marker)) return null
        val value = OrbJSON.dict(OrbJSON.parse(text.substring(start, end))) ?: return null
        if (value["source_mission_id"] !is String) return null
        val raw = value["messages"] as? List<*> ?: return null
        val messages = raw.map {
            val message = OrbJSON.dict(it) ?: return null
            val role = message["role"] as? String ?: return null
            val content = message["content"] as? String ?: return null
            if (role !in setOf("user", "assistant", "context")) return null
            Entry(if (role == "context") "assistant" else role, content)
        }
        return Context(messages, if (rest.isEmpty()) null else rest.removePrefix(marker))
    }

    fun expand(row: OrbRow, depth: Int = 0): List<OrbRow> {
        if (depth > 50 || row.str("role", "sender", "author") !in setOf("user", "operator", "human")) return listOf(row)
        val context = parse(row.str("content", "text", "message") ?: "") ?: return listOf(row)
        val entries = context.messages + listOfNotNull(context.request?.let { Entry("user", it) })
        return entries.flatMapIndexed { index, entry ->
            expand(OrbRow("${row.id}:context:$index", mapOf("role" to entry.role, "content" to entry.content)), depth + 1)
        }
    }
}

/**
 * Reasoning effort per native harness, matching desktop effort.ts and iOS OrbEffort
 * (cases: shared/orb-spec/fixtures/effort-defaults.json).
 */
object OrbEffort {
    val byHarness: Map<String, List<String>> = mapOf(
        "antigravity" to listOf("low", "medium", "high"),
        "codex" to listOf("low", "medium", "high", "xhigh", "max"),
        "claudecode" to listOf("low", "medium", "high", "xhigh", "max"),
        "pi" to listOf("low", "medium", "high", "xhigh"),
    )
    /** The effort a mission runs at when none is chosen (Core's `defaultModelEffort`). */
    const val DEFAULT_EFFORT = "medium"

    fun supportedEfforts(backend: String): List<String> = byHarness[backend].orEmpty()
    fun effortLabel(effort: String): String = if (effort == "xhigh") "XHigh" else effort.replaceFirstChar { it.uppercase() }

    /**
     * The level an unset effort runs at, or null when the harness decides. Antigravity
     * bakes effort into Carbon/Argon/Neon model ids: an id that names a level keeps it,
     * a bare one (or its `-eap` / legacy `agy-*` alias) takes the default.
     */
    fun defaultEffort(backend: String, model: String): String? {
        if (backend != "antigravity") return DEFAULT_EFFORT.takeIf { it in supportedEfforts(backend) }
        for (base in listOf("gemini-4-carbon", "agy-model", "gemini-4-argon", "agy-demo", "gemini-4-neon")) {
            if (model == base) return DEFAULT_EFFORT
            if (!model.startsWith("$base-")) continue
            val tier = model.removePrefix("$base-")
            if (tier in setOf("low", "medium", "high")) return tier
            if (tier == "eap" && base.startsWith("gemini-4-")) return DEFAULT_EFFORT
        }
        return null
    }

    fun defaultEffortLabel(backend: String, model: String): String =
        defaultEffort(backend, model)?.let { "Default (${effortLabel(it)})" } ?: "Default"
}
