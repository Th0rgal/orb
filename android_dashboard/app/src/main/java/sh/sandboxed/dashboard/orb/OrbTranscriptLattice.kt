package sh.sandboxed.dashboard.orb

internal class IntervalSet<T : Comparable<T>>(private val adjacent: (T, T) -> Boolean) {
    private val spans = java.util.TreeMap<T, T>()
    fun add(start: T, end: T = start) {
        require(start <= end)
        val previous = spans.floorEntry(start)
        val low = if (previous != null && (previous.value >= start || adjacent(previous.value, start))) previous.key else start
        var high = end
        while (true) {
            val next = spans.ceilingEntry(low) ?: break
            if (next.key > high && !adjacent(high, next.key)) break
            high = maxOf(high, next.value)
            spans.remove(next.key)
        }
        spans[low] = high
    }
    fun through(start: T): T? = spans.floorEntry(start)?.value?.takeIf { it >= start }
    fun ranges() = spans.toMap()
}

internal fun OrbRow.sequenceLong() = ((raw["sequence"] ?: raw["seq"]) as? Number)?.toLong()

internal class OrbTranscriptLattice {
    private val rows = linkedMapOf<String, OrbRow>()
    val rawIntervals = IntervalSet<Long> { left, right -> left != Long.MAX_VALUE && left + 1 == right }
    val covered = IntervalSet<Long> { left, right -> left != Long.MAX_VALUE && left + 1 == right }
    val spineSeqs = mutableSetOf<Long>()
    var context: OrbDict? = null
        private set

    fun observeContext(value: OrbDict?) {
        if (value == null || value["revision"] !is Number) return
        val order = compareBy<OrbDict> { (it["epoch"] as? Number)?.toLong() ?: 0L }
            .thenBy { (it["revision"] as Number).toLong() }
        if (context == null || order.compare(value, context!!) > 0) context = value
    }

    fun join(events: List<OrbRow>): OrbTranscriptLattice {
        for (row in events) {
            row.sequenceLong()?.let { seq ->
                if (row.raw["_spine"] == true) spineSeqs.add(seq) else {
                    val from = minOf(seq, firstSequence(row) ?: seq)
                    rawIntervals.add(from, seq)
                    covered.add(from, seq)
                }
            }
            val key = storageKey(row)
            val old = rows[key]
            val best = if (old == null || quality.compare(row, old) >= 0) row else old
            val presentation = old?.dict("metadata")?.get("presentation") ?: row.dict("metadata")?.get("presentation")
            val metadata = best.dict("metadata").orEmpty()
            rows[key] = if (presentation == null || metadata["presentation"] == presentation) best
            else best.copy(raw = best.raw + ("metadata" to (metadata + ("presentation" to presentation))))
        }
        return this
    }

    /** [since] is the cursor the page was asked for. Core rewrites growing rows in place, so a page
     *  skips the sequences they left behind; it still covers its whole range. */
    fun open(bundle: OrbDict, since: Long? = null): OrbTranscriptLattice {
        observeContext(OrbJSON.dict(bundle["context"]))
        val gap = OrbJSON.dict(bundle["gap"])
        val from = (gap?.get("from_seq") as? Number)?.toLong()
        val to = (gap?.get("to_seq") as? Number)?.toLong()
        if (from != null && to != null && from <= to && bundle["gap_spine"] is List<*>) covered.add(from, to)
        val events = OrbJSON.dictList(bundle["events"]).map { OrbRow(it) }
        val last = (bundle["page_max_seq"] as? Number)?.toLong()
        val first = if (gap == null && since != null) since + 1 else events.firstOrNull()?.let { firstSequence(it) }
        if (events.isNotEmpty() && first != null && last != null && first <= last) {
            rawIntervals.add(first, last)
            covered.add(first, last)
        }
        return join(spine(bundle)).join(events)
    }

    fun appliedThrough(previous: Long?): Long? {
        val start = previous?.let { if (it == Long.MAX_VALUE) return it else it + 1 }
            ?: rawIntervals.ranges().keys.firstOrNull() ?: return null
        return covered.through(start) ?: previous
    }

    fun events() = rows.values.sortedWith(compareBy<OrbRow> { it.sequenceLong() ?: Long.MAX_VALUE }.thenBy { identity(it) })

    companion object {
        fun storageKey(row: OrbRow) = row.sequenceLong()?.let { "${row.str("mission_id").orEmpty()}:seq:$it" } ?: identity(row)

        fun spine(bundle: OrbDict) = (OrbJSON.dictList(bundle["spine"]) + OrbJSON.dictList(bundle["gap_spine"]))
            .map { OrbRow(it + ("_spine" to true)) }

        fun identity(row: OrbRow): String {
            val scope = row.str("mission_id").orEmpty()
            val kind = when (val type = row.str("event_type", "type", "role")) {
                "assistant" -> if (row.raw["canonical"] == true) "assistant_message_canonical" else "assistant_message"
                "user" -> "user_message"
                else -> type.orEmpty()
            }
            val client = row.str("client_message_id") ?: OrbJSON.str(row.dict("metadata"), "client_message_id")
            if (kind in setOf("user", "user_message") && !client.isNullOrBlank()) return "$scope:user:client:$client"
            return "$scope:$kind:" + (row.sequenceLong()?.let { "seq:$it" } ?: "id:${row.id}")
        }

        fun coversThrough(events: List<OrbRow>, cursor: Long?): Boolean {
            val start = events.firstOrNull()?.let { firstSequence(it) } ?: return false
            if (cursor == null || cursor < start) return false
            val raw = IntervalSet<Long> { left, right -> left != Long.MAX_VALUE && left + 1 == right }
            for (event in events) {
                if (event.raw["_spine"] != true) event.sequenceLong()?.let { raw.add(minOf(it, firstSequence(event) ?: it), it) }
            }
            return (raw.through(start) ?: return false) >= cursor
        }

        private fun revision(row: OrbRow) = ((row.raw["revision"] ?: row.dict("metadata")?.get("revision")) as? Number)?.toLong() ?: 0L

        private fun detail(it: OrbRow) =
            when {
                it.raw["_spine"] == true -> 0
                it.raw["truncated"] == true || it.raw["payload_truncated"] == true || it.dict("metadata")?.get("truncated") == true -> 1
                else -> 2
            }

        fun prefetchUpdates(existing: List<OrbRow>, page: List<OrbRow>): List<OrbRow> {
            val current = existing.associateBy(::storageKey)
            return page.filter { row ->
                val old = current[storageKey(row)]
                old == null || detail(row) > detail(old) || revision(row) > revision(old) ||
                    (old.str("event_type") !in OrbConversationHistory.eventTypes && old.str("role") == null)
            }
        }

        private val quality = compareBy<OrbRow>(::detail).thenBy(::revision)
            .thenBy { it.raw["id"] is Number }.thenBy { it.str("content").orEmpty().length }
            .thenBy { it.raw.size }.thenBy { it.raw.toSortedMap().toString() }

        fun thoughtField(row: OrbRow, key: String): Any? = row.dict("metadata")?.get(key) ?: row.raw[key]

        private const val COVERS_FROM = "_covers_from"

        /** The first sequence this row stands for: a joined thought covers the pieces before it. */
        fun firstSequence(row: OrbRow): Long? =
            ((row.raw[COVERS_FROM] ?: thoughtField(row, "from_sequence")) as? Number)?.toLong() ?: row.sequenceLong()

        /**
         * A thought is one event that Core rewrites as it grows, each time at a new sequence. Keep one
         * row per thought, at its newest sequence. A page can shorten an old thought, so the longest
         * text wins. The kept row still covers the sequences of the revisions right before it.
         */
        fun newestThoughts(rows: List<OrbRow>): List<OrbRow> {
            if (rows.none { thoughtField(it, "thought_id") != null }) return rows
            val at = HashMap<Any, Int>()
            val out = ArrayList<OrbRow?>(rows.size)
            for (row in rows) {
                val id = thoughtField(row, "thought_id")
                val index = id?.let { at.put(it, out.size) }
                val old = index?.let { out[it] }
                if (old == null) { out.add(row); continue }
                out[index!!] = null
                fun text(it: OrbRow) = (it.raw["content"] as? String).orEmpty()
                val fuller = if (text(old).length > text(row).length) old else row
                val from = firstSequence(old)?.takeIf { (firstSequence(row) ?: Long.MAX_VALUE) <= (old.sequenceLong() ?: Long.MIN_VALUE) + 1 }
                val done = thoughtField(old, "done") == true || thoughtField(row, "done") == true
                out.add(row.copy(raw = row.raw + ("content" to text(fuller)) + ("metadata" to (fuller.dict("metadata").orEmpty() + ("done" to done))) +
                    (from?.let { mapOf(COVERS_FROM to it) } ?: emptyMap())))
            }
            return out.filterNotNull()
        }

        fun merge(existing: List<OrbRow>, incoming: List<OrbRow>) =
            if (incoming.isEmpty()) existing else newestThoughts(OrbTranscriptLattice().join(existing).join(incoming).events())

        fun tail(messages: List<OrbRow>): List<OrbDict> {
            val result = mutableListOf<OrbDict>()
            var bytes = 2
            for (row in messages.takeLast(16).asReversed()) {
                if (OrbConversationHistory.isOptimisticLocal(row)) continue
                val compact = row.raw.filterKeys { it in tailFields } + ("id" to (row.raw["id"] ?: row.id))
                bytes += OrbJSON.stringify(compact).toByteArray().size + 1
                if (bytes >= 15000) {
                    if (result.isEmpty()) {
                        val preview = compact.filterKeys { it != "metadata" } + mapOf(
                            "_spine" to true, "content" to ("…" + row.str("content").orEmpty().takeLast(1800)),
                            "metadata" to mapOf("presentation" to OrbJSON.str(row.dict("metadata"), "presentation"))
                        )
                        if (OrbJSON.stringify(listOf(preview)).toByteArray().size < 15000) result.add(preview)
                    }
                    break
                }
                result.add(compact)
            }
            return result.asReversed()
        }

        private val tailFields = setOf("mission_id", "sequence", "role", "content", "metadata", "success", "canonical", "_spine",
            "bubble_id", "revision", "client_message_id", "created_at", "sender_username", "event_type")
    }
}
