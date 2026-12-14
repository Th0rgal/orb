package sh.sandboxed.dashboard.orb

import java.io.File
import sh.sandboxed.dashboard.BuildConfig

/** Recovery is authorized by /open. Disk can supply a scoped resume hint only. */
internal object OrbAnswerRecovery {
    data class Scope(
        val account: String,
        val mission: String,
        val epoch: ULong,
        val generation: ULong,
        val job: String,
        val projection: String,
    )

    enum class Action { REFUSED, PENDING, FETCH_PAGE, FETCH_BODY, COMPLETE, NO_OUTPUT, FAILED, CANCELLED, RETRY }

    data class Observation(
        val scope: Scope?, val through: ULong, val action: Action, val commit: Boolean,
        // Set only by the canary for a fully attested, immutable row.
        val body: OrbRow? = null,
        // Shadow observations have not passed the canary's merge checks.
        val resumable: Boolean = false,
        val notice: OrbDict? = null,
        // Transient identity for observation only. Never grants delivery or cursor reuse.
        val checkedRow: OrbRow? = null,
    )

    private val refused = Observation(null, 0uL, Action.REFUSED, false)

    // IDs in the recovery envelope use canonical unsigned decimal strings. The
    // existing /open numeric fields are parsed as exact Int or Long by OrbJSON.
    private fun word(value: Any?): ULong? {
        val s = value as? String ?: return null
        if (s.length !in 1..20 || (s.length > 1 && s[0] == '0') || s.any { it !in '0'..'9' }) return null
        return s.toULongOrNull()
    }

    private fun number(value: Any?): ULong? = when (value) {
        is Int -> value.takeIf { it >= 0 }?.toULong()
        is Long -> value.takeIf { it >= 0 }?.toULong()
        else -> null
    }

    // Read only from the preview app's private directory, never an exported intent.
    fun enabled(dir: File, id: String): Boolean {
        if (!BuildConfig.DEBUG || id.isBlank()) return false
        val file = File(dir, "answer-recovery-canary")
        return runCatching { file.length() in 1..256 && file.readText().trim() == id }.getOrDefault(false)
    }

    // A malformed flag is neither proof of a complete row nor permission
    // to replace immutable content. Core may omit a flag or send null.
    private fun preview(row: OrbRow): Boolean? {
        val meta = row.dict("metadata")
        var partial = false
        for (fields in listOfNotNull(row.raw, meta)) {
            val evidence = fields["completion_evidence"] ?: continue
            val obj = OrbJSON.dict(evidence) ?: return null
            val source = obj["classification_source"] ?: continue
            if (source !is String) return null
            if (source == "partial_turn_interrupted") partial = true
        }
        // Tool and status payloads need not use the assistant success schema.
        val type = row.raw["event_type"]
        if ((type == null || type == "assistant_message" || type == "assistant_message_canonical") &&
            row.messageSuccess() == null) return null
        for (key in listOf("bubble_id", "revision", "success")) {
            val top = row.raw[key] ?: continue
            if (meta?.get(key) != null && top != meta[key]) return null
        }
        for (key in listOf("partial", "truncated", "inbox_preview")) {
            for (value in listOf(row.raw[key], meta?.get(key))) {
                when (value) {
                    true -> partial = true
                    null, false -> Unit
                    else -> return null
                }
            }
        }
        return partial
    }

    // Core's row ID is numeric. The separate opaque event ID is nullable.
    private fun stored(row: OrbRow): Boolean = number(row.raw["id"]) != null &&
        (row.raw["event_id"] == null || row.raw["event_id"] is String)

    private fun binding(account: String, missionId: String, page: OrbDict, ref: OrbDict): Scope? {
        val mission = OrbJSON.dict(page["mission"]) ?: return null
        if (account.isBlank() || missionId.isBlank() || number(page["protocol"]) != 1uL || number(ref["version"]) != 1uL ||
            ref["mission"] != missionId || mission["id"] != missionId || ref["projection"] != "events" ||
            (page["reset"] ?: false) != false ||
            (page["next_cursor"] != null && number(page["next_cursor"]) == null) ||
            (page["max_seq"] != null && number(page["max_seq"]) == null)
        ) return null
        val epoch = word(ref["epoch"])?.takeIf { it > 0uL } ?: return null
        val generation = word(ref["generation"])?.takeIf { it > 0uL } ?: return null
        if (number(mission["run_generation"]) != generation) return null
        val job = (ref["job"] as? String)?.takeIf { it.isNotBlank() } ?: return null
        return Scope(account, missionId, epoch, generation, job, "events")
    }

    private val noticeKeys = setOf("mission", "projection", "epoch", "generation", "job", "version", "terminal", "message", "outcome")
    private fun sameNotice(a: OrbDict, b: OrbDict) = noticeKeys.all { a[it] == b[it] }

    fun observe(
        account: String,
        missionId: String,
        page: OrbDict,
        rows: Sequence<OrbRow>,
        since: Long?,
        previous: Observation?,
        exhausted: Boolean = false,
    ): Observation? {
        val raw = page["recovery"] ?: return null
        val ref = OrbJSON.dict(raw) ?: return refused
        val scope = binding(account, missionId, page, ref) ?: return refused
        val terminal = word(ref["terminal"])?.takeIf { it > 0uL } ?: return refused
        val after = word(ref["after"]) ?: return refused
        val through = word(ref["through"]) ?: return refused
        val start = if (since != null) {
            if (since < 0 || previous?.scope != scope || previous.through != since.toULong()) return refused
            since.toULong()
        } else if (page["has_more"] == true) {
            val first = number(page["next_cursor"])?.takeIf { it > 0uL } ?: return refused
            first - 1uL
        } else 0uL
        val end = if (page["page_max_seq"] == null) start else number(page["page_max_seq"]) ?: return refused
        if (after != start || through != end || end < start) return refused
        val kind = when (ref["outcome"]) {
            "text" -> 1
            "no_output" -> 2
            "failed" -> 3
            "cancelled" -> 4
            else -> return refused // Includes incomplete, which has no authoritative reference.
        }
        if (kind != 1 && ref["message"] != null) return refused
        val message = if (kind == 1) word(ref["message"]) ?: return refused else 0uL
        val hits = rows.filter { number(it.raw["sequence"]) == message }.take(2).toList()
        if (hits.size > 1) return refused
        val row = hits.firstOrNull()
        val meta = row?.dict("metadata")
        val found = row != null && stored(row) && row.raw["event_type"] == "assistant_message" &&
            row.raw["mission_id"] == missionId && meta?.get("answer_generation") == ref["generation"] &&
            meta?.get("answer_job") == scope.job && row.messageSuccess() == true && preview(row) == false &&
            !(row.raw["content"] as? String).isNullOrBlank()
        if (!OrbKernel.nativeLoaded) return refused
        // Every correction has a fresh sequence. Pass the bit pattern to JNI
        // even for values above Long.MAX_VALUE, as required by the UInt64 ABI.
        val seq = if (found) message.toLong() else 0L
        val code = try {
            OrbKernel.orbRecoverAnswerStep(
                1, 1, kind, if (exhausted) 1 else 0, start.toLong(), after.toLong(), through.toLong(),
                terminal.toLong(), message.toLong(), message.toLong(), seq, seq
            )
        } catch (_: UnsatisfiedLinkError) {
            return refused
        }
        val action = when (code and 15) {
            1 -> Action.PENDING
            2 -> Action.FETCH_PAGE
            3 -> Action.FETCH_BODY
            4 -> Action.COMPLETE
            5 -> Action.NO_OUTPUT
            6 -> Action.FAILED
            7 -> Action.CANCELLED
            8 -> Action.RETRY
            else -> return refused
        }
        val checkedRow = if (found && action == Action.COMPLETE) row else null
        return Observation(scope, through, action, code and 16 != 0, checkedRow = checkedRow)
    }

    data class Delivery(
        val observation: Observation, val rows: List<OrbRow> = emptyList(),
        val covered: Set<Int> = emptySet(),
    ) {
        val incomplete get() = observation.action == Action.RETRY || observation.action == Action.REFUSED
    }

    // A Compose snapshot may predate the authoritative replacement already
    // committed by warm sync. Never overlay an unstored copy on that row.
    fun liveOverlay(base: List<OrbRow>, visible: List<OrbRow>): List<OrbRow> {
        val persisted = base.asSequence().filter(::stored).mapNotNull { it.int("sequence", "seq") }.toSet()
        return visible.filterNot { it.raw["id"] == null && it.int("sequence", "seq") in persisted }
    }

    // Live sequences can be Long while the disk parser returns small integers
    // as Int. Preserve all wire fields and never coerce numeric strings.
    private fun sameWireRow(row: OrbRow, other: Any?): Boolean =
        row.raw == other || OrbJSON.toJsonElement(row.raw) == OrbJSON.toJsonElement(other)

    // Only the new /open events can attest body identity. Disk snapshots do not
    // retain the epoch. Check existing rows separately before replacing a preview.
    private fun compatible(base: List<OrbRow>, incoming: List<OrbRow>, history: Boolean = false, checkpoint: Boolean = false): Boolean {
        if (incoming.any { preview(it) == null }) return false
        val delivered = incoming.associateBy { it.int("sequence") }
        return base.all { old ->
            val row = delivered[old.int("sequence")] ?: return@all true
            val type = row.raw["event_type"]
            // The merged cache also contains untouched live rows. They are
            // not a replacement or evidence of an authoritative answer.
            if (checkpoint && old.raw["id"] == null && row.raw["id"] == null &&
                sameWireRow(old, row.raw)
            ) return@all true
            if (!stored(row)) return@all false
            val projection = history && old.raw["event_type"] == null
            if (projection) {
                val role = when (type) {
                    "user_message" -> "user"
                    "assistant_message", "assistant_message_canonical" -> "assistant"
                    else -> return@all false
                }
                if (old.raw["role"] != role || (old.raw["type"] != null && old.raw["type"] != type)) return@all false
                if (old.raw["canonical"] != null && old.raw["canonical"] != (type == "assistant_message_canonical")) return@all false
            } else if (old.raw["event_type"] != type) return@all false
            if (old.raw["mission_id"] != null && old.raw["mission_id"] != row.raw["mission_id"]) return@all false
            if (old.raw["id"] != null && number(old.raw["id"]) != number(row.raw["id"])) return@all false
            if (old.raw["event_id"] != null && old.raw["event_id"] != row.raw["event_id"]) return@all false
            when (preview(old)) {
                true -> return@all true
                null -> return@all false
                false -> Unit
            }
            // Only the stored side has to supply a DB id. Any known id
            // on a live or projected row already had to match above.
            if (old.raw["content"] != row.raw["content"]) return@all false
            if (type != "assistant_message" && type != "assistant_message_canonical") return@all true
            val before = old.dict("metadata")
            val after = row.dict("metadata")
            if (preview(row) != false) return@all false
            // preview validated both copies. Only projected history can
            // omit known fields or contain defaults added by merge.
            val merged = history && old.raw["role"] == "assistant" && old.raw["canonical"] is Boolean
            fun matches(key: String, default: Any): Boolean {
                val prior = old.raw[key] ?: before?.get(key)
                val incomingValue = row.raw[key] ?: after?.get(key)
                if (prior == incomingValue || (projection && prior == null)) return true
                return (projection || merged) && incomingValue == null && prior == default && before?.get(key) == null
            }
            if (!matches("bubble_id", "text_delta_latest") || !matches("revision", 0)) return@all false
            if (projection) old.messageSuccess() == true && row.messageSuccess() == true
            else old.messageSuccess() == row.messageSuccess()
        }
    }

    private fun pageRows(page: OrbDict, id: String): MutableList<OrbRow>? {
        val rows = mutableListOf<OrbRow>()
        val seen = mutableSetOf<ULong>()
        for (field in listOf("events", "spine")) {
            if (field == "spine" && page[field] == null) continue
            for (raw in (page[field] as? List<*>) ?: return null) {
                val row = OrbRow(OrbJSON.dict(raw) ?: return null)
                val seq = number(row.raw["sequence"]) ?: return null
                if (seq > Int.MAX_VALUE.toULong() || !seen.add(seq) || row.raw["mission_id"] != id) return null
                if (preview(row) == null) return null
                rows.add(row)
            }
        }
        return rows
    }

    // A live row can be newer than the last covered page. Only the same
    // account and mission can reuse a materialized canary observation.
    // anchor() checks epoch, generation, job and projection on the response.
    fun requestCursor(
        account: String, id: String, previous: Observation?, lastSeq: Int?, retry: Boolean,
    ): Long? {
        val scope = previous?.scope
        if (scope != null && scope.account == account && scope.mission == id &&
            previous.through in 1uL..Int.MAX_VALUE.toULong() && previous.resumable
        ) return previous.through.toLong()
        return lastSeq?.toLong()?.takeIf { it > 0 && !retry && previous == null }
    }

    data class Anchor(val page: OrbDict, val since: Long?)

    /** Never treat the disk high-water mark as attested coverage. A fresh
     * tail may supply a missing witness, never excuse a scope or row conflict.
     * This runs before the normal page merge could overwrite an existing row. */
    suspend fun anchor(
        account: String, id: String, initial: OrbDict, since: Long?, previous: Observation?,
        events: List<OrbRow>, history: List<OrbRow>, current: () -> Boolean,
        fresh: suspend () -> OrbDict?,
    ): Anchor? {
        if (initial["recovery"] == null) return Anchor(initial, since)
        val ref = OrbJSON.dict(initial["recovery"]) ?: return null
        val source = binding(account, id, initial, ref) ?: return null
        if (!current()) return null
        // A later turn can supersede an otherwise valid checkpoint. Its
        // suffix is only a signal to fetch a fresh, independently bound tail.
        val old = previous?.scope
        val advanced = since != null && old != null && previous.resumable &&
            old.account == account && old.mission == id && old.epoch == source.epoch &&
            source.generation > old.generation && previous.through == since.toULong()
        if (since != null && (since < 0 || word(ref["after"]) != since.toULong())) return null
        if (since != null && !advanced && (old != null && old != source ||
                previous?.notice?.let { !sameNotice(it, ref) } == true)) return null
        val missing = since != null && (advanced || old == null || previous.through != since.toULong())
        val page = if (missing) fresh() ?: return null else initial
        if (!current()) return null
        val notice = OrbJSON.dict(page["recovery"]) ?: return null
        if (!sameNotice(ref, notice)) return null
        val start = if (missing) null else since
        val rows = pageRows(page, id) ?: return null
        val decision = observe(account, id, page, rows.asSequence(), start, previous) ?: return null
        if (decision.action == Action.REFUSED || decision.scope != source) return null
        val messages = rows.filter { it.str("event_type") in OrbConversationHistory.eventTypes }
        if (!compatible(events, messages) || !compatible(history, messages, history = true)) return null
        return Anchor(page, start)
    }

    // A non-dictionary trailer stays invisible to legacy OrbJSON.dictList.
    // It lives in the same rename as the events. An ordinary writer removes it.
    private const val FORMAT = "orb-answer-v1"

    fun checkpoint(
        account: String, id: String, existing: List<OrbRow>, rows: List<OrbRow>, delivery: Delivery,
        allowRowsOnly: Boolean = false,
    ): List<Any>? {
        val observation = delivery.observation
        val scope = observation.scope ?: return null
        val notice = observation.notice ?: return null
        if (!observation.resumable || scope.account != account || scope.mission != id ||
            observation.through !in 1uL..Int.MAX_VALUE.toULong() || rows.isEmpty() ||
            rows.any { it.raw["mission_id"] != id && !OrbPersistable.isEphemeralMissionRow(it.raw) }) return null
        val retained = rows.mapNotNullTo(mutableSetOf()) { it.int("sequence") }
        // A live update may already be in the read cache but not yet in Compose.
        if (existing.any { old ->
                val seq = old.int("sequence")
                seq != null && seq.toLong() > observation.through.toLong() && seq !in retained
            } || !compatible(existing, rows.filter { it.str("event_type") in OrbConversationHistory.eventTypes }, checkpoint = true)) return null
        // Only representation limits may omit the trailer. The same scope,
        // immutable-row and compare-and-set checks apply to ordinary rows.
        val body = observation.body
        if (body != null && !compatible(listOf(body), rows)) return null
        if (!retained.containsAll(delivery.covered) || rows.any { OrbPersistable.isEphemeralMissionRow(it.raw) } ||
            (body != null && rows.none { it === body })
        ) return if (allowRowsOnly) rows.map { it.raw } else null
        return rows.map { it.raw } + listOf(listOf(FORMAT, account, rows.size, observation.through.toString(), notice))
    }

    /** No action or completion bit is restored. A fresh /open must attest
     * the same terminal, scope and cursor, and materialize the exact answer. */
    fun restore(account: String, id: String, rows: List<OrbRow>, payload: Any?): Observation? {
        val data = payload as? List<*> ?: return null
        val tail = data.lastOrNull() as? List<*> ?: return null
        if (tail.size != 5 || tail[0] != FORMAT || tail[1] != account || tail[2] != rows.size ||
            rows.isEmpty() || data.size != rows.size + 1 ||
            rows.indices.any { !sameWireRow(rows[it], data[it]) || rows[it].raw["mission_id"] != id }) return null
        val through = word(tail[3])?.takeIf { it in 1uL..Int.MAX_VALUE.toULong() } ?: return null
        val ref = OrbJSON.dict(tail[4]) ?: return null
        val generation = word(ref["generation"])?.takeIf { it <= Long.MAX_VALUE.toULong() } ?: return null
        val scope = binding(account, id, mapOf("protocol" to 1,
            "mission" to mapOf("id" to id, "run_generation" to generation.toLong())), ref) ?: return null
        return Observation(scope, through, Action.RETRY, false, resumable = true, notice = ref)
    }

    fun rejected() = Delivery(refused)

    /** Refusal may offer Retry but must never replace a trusted observation
     * or authorize even an ordinary rewrite of the cached history. */
    fun forPublication(result: Delivery?, onRefused: () -> Unit): Delivery? {
        if (result?.observation?.action != Action.REFUSED) return result
        onRefused()
        return null
    }

    /** At most three further reads. An exact body read re-attests the same
     * terminal but must never contribute coverage to the enclosing page. */
    suspend fun recover(
        account: String, id: String, initial: OrbDict, since: Long?, previous: Observation?,
        events: List<OrbRow>, history: List<OrbRow>, current: () -> Boolean,
        reanchored: Boolean = false,
        read: suspend (after: Long, limit: Int) -> OrbDict?,
    ): Delivery? {
        val denied = Delivery(refused)
        val ref = OrbJSON.dict(initial["recovery"]) ?: return if (initial["recovery"] == null) null else denied
        var page = initial
        var cursor = since
        var prior = previous
        val delivered = mutableListOf<OrbRow>()
        val target = word(ref["message"])
        val rows = pageRows(page, id) ?: return denied
        val covered = rows.mapNotNullTo(mutableSetOf()) { it.int("sequence") }
        // An empty replay can reuse the same in-memory witness, never a copy
        // rebuilt from disk. observe checks the prior cursor and full scope.
        val witness = previous?.body
        if (since != null && witness != null && number(witness.raw["sequence"]) == target &&
            rows.none { number(it.raw["sequence"]) == target } && events.any { it === witness }
        ) rows.add(witness)
        var decision = observe(account, id, page, rows.asSequence(), cursor, prior) ?: return denied
        // Android's list merge keys are Int. Never let a high word alias a visible row.
        if (decision.through > Int.MAX_VALUE.toULong() || (target != null && target > Int.MAX_VALUE.toULong())) return denied
        val budget = if (reanchored) 2 else 3
        for (attempt in 1..budget) {
            if (!current()) return null
            val exact = decision.action == Action.FETCH_BODY
            if (!exact && decision.action != Action.FETCH_PAGE) break
            val after = if (exact) (target ?: return denied).toLong() - 1 else decision.through.toLong()
            val next = read(after, if (exact) 1 else 150) ?: break
            if (!current()) return null
            val proof = OrbJSON.dict(next["recovery"]) ?: return denied
            if (!sameNotice(ref, proof)) return denied
            val end = number(next["page_max_seq"])?.takeIf { it <= Int.MAX_VALUE.toULong() }?.toLong() ?: break
            if (end <= after) break
            val incoming = (next["events"] as? List<*>)?.map { OrbRow(OrbJSON.dict(it) ?: return denied) } ?: return denied
            val seen = mutableSetOf<Long>()
            for (row in incoming) {
                val seq = number(row.raw["sequence"])?.toLong() ?: return denied
                if (preview(row) == null) return denied
                if (seq <= after || seq > end || !seen.add(seq) || row.raw["mission_id"] != id) return denied
            }
            if (exact) {
                val mission = OrbJSON.dict(next["mission"]) ?: return denied
                if (number(next["protocol"]) != 1uL || (next["reset"] ?: false) != false ||
                    mission["id"] != id || number(mission["run_generation"]) != decision.scope?.generation ||
                    proof["after"] != after.toString() || proof["through"] != end.toString() ||
                    end != after + 1 || incoming.size != 1) return denied
                if (!compatible(rows, incoming)) return denied
                rows.removeAll { number(it.raw["sequence"]) == target }
                delivered.removeAll { number(it.raw["sequence"]) == target }
            } else {
                cursor = after
                prior = decision
                page = next
            }
            rows.addAll(incoming)
            if (!exact) delivered.addAll(incoming)
            decision = observe(account, id, page, rows.asSequence(), cursor, prior) ?: return denied
            if (!exact && !decision.commit) return denied
            if (exact) break
        }
        if (!current()) return null
        if (decision.action == Action.FETCH_PAGE || decision.action == Action.FETCH_BODY) {
            decision = observe(account, id, page, rows.asSequence(), cursor, prior, exhausted = true) ?: return denied
        }
        if (decision.action == Action.REFUSED) return denied
        // Every accepted range survives exhaustion. An exact lookup is not
        // a range and only contributes a fully attested, materialized body.
        if (decision.action == Action.COMPLETE) {
            val body = rows.singleOrNull { number(it.raw["sequence"]) == target } ?: return denied
            if (delivered.none { it === body }) delivered.add(body)
            decision = decision.copy(body = body)
        }
        if (!compatible(events, delivered) || !compatible(history, delivered, history = true)) return denied
        delivered.mapNotNullTo(covered) { it.int("sequence") }
        return Delivery(decision.copy(resumable = true, notice = ref.filterKeys { it in noticeKeys }), delivered, covered)
    }
}
