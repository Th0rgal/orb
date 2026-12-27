package sh.sandboxed.dashboard.orb

/** Null or absent copies carry no claim. Reject malformed or conflicting
 * flags, and preserve an explicit failure separately from an invalid row. */
internal fun OrbRow.messageSuccess(): Boolean? {
    val data = dict("data")
    val top = raw["success"]
    val nested = dict("metadata")?.get("success")
    if (top == null && nested == null && data == null) return true
    var known: Boolean? = null
    for (value in listOf(top, nested, data?.get("success"), OrbJSON.dict(data?.get("metadata"))?.get("success"))) {
        if (value == null) continue
        if (value !is Boolean || (known != null && known != value)) return null
        known = value
    }
    return known ?: true
}

/** Conversation messages reconcile together; raw tails never own older history. */
object OrbConversationHistory {
    // Keep the wire prompt for matching. Different attachments can have identical display text.
    fun optimisticUser(localId: String, missionId: String?, content: String, clientId: String? = null) =
        OrbRow(localId, buildMap<String, Any?> {
            put("role", "user")
            put("content", content.trim())
            put("created_at", java.time.Instant.now().toString())
            put("optimistic_local", true)
            if (missionId != null) {
                put("mission_id", missionId)
                if (clientId != null) put("client_message_id", clientId)
            }
        })

    val eventTypes = setOf("user_message", "assistant_message", "assistant_message_canonical")
    fun forMission(rows: List<OrbRow>, missionId: String): List<OrbRow> =
        rows.filter { it.str("mission_id") == missionId }

    fun isOptimisticLocal(row: OrbRow): Boolean =
        row.raw["optimistic_local"] == true ||
            (row.id.startsWith("local-") && !row.id.startsWith("local-origin-"))

    /**
     * Preserves trailing optimistic (`local-*`) user messages from [current] when a fresh
     * authoritative [fetched] history snapshot does not yet include them (e.g. while a local
     * NPU/SideSystem follow-up is decoding or Core has not yet committed the `user_message`
     * event). Once [fetched] contains a matching user message after the previous authoritative
     * tail, the optimistic copy is dropped cleanly without duplicating it.
     */
    fun preserveOptimistic(current: List<OrbRow>, fetched: List<OrbRow>, targetMission: String? = null): List<OrbRow> {
        if (fetched.isEmpty()) return current
        val trailingOptimistic = current.takeLastWhile { isOptimisticLocal(it) }
        if (trailingOptimistic.isEmpty()) return fetched
        val authBeforeCount = current.size - trailingOptimistic.size
        val newFetchedTail = fetched.drop(minOf(authBeforeCount, fetched.size))
        val deliveredUsers = newFetchedTail
            .filter { (it.str("role", "sender", "author") ?: "").lowercase() in setOf("user", "operator", "human") }
            .toMutableList()
        val stillPending = mutableListOf<OrbRow>()
        for (opt in trailingOptimistic) {
            val optContent = (opt.str("content", "text", "message") ?: "").trim()
            val intent = opt.raw["client_message_id"] as? String
            val matchIdx = deliveredUsers.indexOfFirst { row ->
                val evidence = OrbSendEvidence(row.raw)
                val key = evidence.echoId
                val scope = opt.raw["mission_id"] as? String ?: targetMission
                if (scope != null && !evidence.matchesMission(scope)) false
                else if (intent != null && (key != null || evidence.hasSendIdentity)) intent == key
                else (row.str("content", "text", "message") ?: "").trim() == optContent
            }
            if (matchIdx >= 0) {
                deliveredUsers.removeAt(matchIdx)
            } else {
                stillPending.add(opt)
            }
        }
        if (stillPending.isEmpty()) return fetched
        // If authoritative new rows arrived (e.g. an assistant reply without a user_message event),
        // keep pending optimistic user rows right before those new rows rather than after the reply.
        val splitAt = minOf(authBeforeCount, fetched.size)
        return fetched.take(splitAt) + stillPending + fetched.drop(splitAt)
    }

    fun joinHistory(current: List<OrbRow>, fetched: List<OrbRow>, mission: String): List<OrbRow> {
        val stable = current.filterNot(::isOptimisticLocal)
        val rows = if ((stable + fetched).all { it.sequenceLong() != null } &&
            (stable + fetched).mapNotNull { it.str("mission_id") }.distinct().size <= 1
        ) OrbTranscriptLattice.merge(stable, fetched) else fetched
        return preserveOptimistic(current, rows, mission)
    }

    fun merge(
        history: List<OrbRow>, events: List<OrbRow>, covered: Boolean = false,
        onProjected: ((OrbRow, OrbRow) -> Unit)? = null,
    ): List<OrbRow> {
        val trailingOptimistic = history.takeLastWhile { isOptimisticLocal(it) }
        if (trailingOptimistic.isNotEmpty()) {
            val authHistory = history.dropLast(trailingOptimistic.size)
            val mergedAuth = merge(authHistory, events, covered, onProjected)
            return preserveOptimistic(history, mergedAuth)
        }
        val missions = (history + events).mapNotNull { it.str("mission_id") }.distinct()
        if (missions.size > 1 && history.any { it.str("mission_id") == null }) return history
        if (missions.size > 1) return missions.flatMap { mission ->
            merge(history.filter { it.str("mission_id") == mission }, events.filter { it.str("mission_id") == mission }, covered, onProjected)
        }
        val incoming = events.sortedBy { it.int("sequence", "seq") ?: 0 }.mapNotNull { event ->
            val type = event.str("event_type", "type")
            // Preserve exact message bytes across live, history and stored rows.
            val content = (event.raw["content"] as? String).orEmpty()
            val metadata = event.dict("metadata") ?: emptyMap()
            val sender = (event.str("sender_username") ?: OrbJSON.str(metadata, "sender_username"))?.trim()?.takeIf { it.isNotEmpty() }
            if (type !in eventTypes || content.isBlank() || metadata["queued"] == true || event.messageSuccess() != true) null
            else OrbRow(event.id, event.raw + mapOf("role" to if (type == "user_message") "user" else "assistant", "content" to content,
                "canonical" to (type == "assistant_message_canonical"),
                "bubble_id" to (event.raw["bubble_id"] ?: metadata["bubble_id"] ?: "text_delta_latest"),
                "revision" to (event.raw["revision"] ?: metadata["revision"] ?: 0)) +
                (event.int("sequence", "seq")?.let { mapOf("sequence" to it) } ?: emptyMap()) +
                (sender?.let { mapOf("sender_username" to it) } ?: emptyMap())).also { onProjected?.invoke(event, it) }
        }
        if (history.isEmpty()) return incoming
        if (history.all { it.int("sequence") != null } && incoming.all { it.int("sequence") != null }) {
            // The first visible row may be a live notice beyond a covered suffix.
            val first = if (covered) 0 else history.minOf { it.int("sequence")!! }
            return OrbTranscriptLattice.merge(history, incoming.filter { it.int("sequence")!! >= first })
        }
        fun key(row: OrbRow) = (row.str("role") ?: "") + "\u0000" + (row.str("content") ?: "").trim()
        val anchor = incoming.indexOfLast { key(it) == key(history.last()) }
        return if (anchor < 0) history else history + incoming.drop(anchor + 1)
    }
    /** Mirrors desktop canonical bubble revisions and terminal receipts; storage keeps every sequence. */
    fun visible(rows: List<OrbRow>): List<OrbRow> {
        val missions = rows.mapNotNull { it.str("mission_id") }.distinct()
        if (missions.size > 1) return missions.flatMap { mission -> visible(rows.filter { it.str("mission_id") == mission }) }
        val result = mutableListOf<OrbRow>()
        val bubbles = mutableMapOf<String, Int>()
        val native = mutableListOf<Int>()
        for (row in rows) {
            if (row.str("role") == "user") {
                bubbles.clear(); native.clear(); result.add(row); continue
            }
            if (row.messageSuccess() != true) continue
            val bubble = row.str("bubble_id") ?: "text_delta_latest"
            if (row.raw["canonical"] == true) {
                val index = bubbles[bubble]
                if (index != null) {
                    if ((row.int("revision") ?: 0) >= (result[index].int("revision") ?: 0)) result[index] = row
                } else {
                    bubbles[bubble] = result.size
                    if (bubble.startsWith("antigravity:") || bubble.startsWith("opencode:")) native.add(result.size)
                    result.add(row)
                }
                continue
            }
            val text = row.str("content")?.trim() ?: ""
            val receipt = native.isNotEmpty() && (text == native.joinToString("") { result[it].str("content") ?: "" }.trim() || text == result[native.last()].str("content")?.trim())
            if (!receipt) {
                val index = bubbles[bubble]
                if (index != null) result[index] = row else result.add(row)
            }
            bubbles.clear(); native.clear()
        }
        return result
    }

}
