package sh.sandboxed.dashboard.orb

import java.io.File
import sh.sandboxed.dashboard.BuildConfig

/** A volatile decision. Never persist this as a history cursor. */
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

    private fun preview(row: OrbRow): Boolean {
        val meta = row.dict("metadata")
        val evidence = OrbJSON.dict(meta?.get("completion_evidence"))
        return evidence?.get("classification_source") == "partial_turn_interrupted" ||
            listOf("partial", "truncated", "inbox_preview").any {
                (row.raw[it] ?: false) != false || (meta?.get(it) ?: false) != false
            }
    }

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

    private fun sameNotice(a: OrbDict, b: OrbDict): Boolean =
        listOf("mission", "projection", "epoch", "generation", "job", "version", "terminal", "message", "outcome")
            .all { a[it] == b[it] }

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
        val found = row != null && row.raw["event_type"] == "assistant_message" &&
            row.raw["mission_id"] == missionId && meta?.get("answer_generation") == ref["generation"] &&
            meta?.get("answer_job") == scope.job && (meta["success"] ?: true) == true && !preview(row) &&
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
        return Observation(scope, through, action, code and 16 != 0)
    }

    data class Delivery(val observation: Observation, val rows: List<OrbRow> = emptyList()) {
        val incomplete get() = observation.action == Action.RETRY || observation.action == Action.REFUSED
    }

    // Only the new /open events can attest body identity. Disk snapshots do not
    // retain the epoch. Check existing rows separately before replacing a preview.
    private fun compatible(base: List<OrbRow>, incoming: List<OrbRow>): Boolean {
        val delivered = incoming.associateBy { it.int("sequence") }
        return base.all { old ->
            val row = delivered[old.int("sequence")] ?: return@all true
            val type = old.str("event_type")
            (type == null || type == row.str("event_type")) && (preview(old) ||
                (old.raw["id"] == row.raw["id"] && old.raw["content"] == row.raw["content"]))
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
                rows.add(row)
            }
        }
        return rows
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
        if (since != null && (since < 0 || word(ref["after"]) != since.toULong() ||
                previous?.scope != null && previous.scope != source)) return null
        val missing = since != null && (previous?.scope == null || previous.through != since.toULong())
        val page = if (missing) fresh() ?: return null else initial
        if (!current()) return null
        val notice = OrbJSON.dict(page["recovery"]) ?: return null
        if (!sameNotice(ref, notice)) return null
        val start = if (missing) null else since
        val rows = pageRows(page, id) ?: return null
        val decision = observe(account, id, page, rows.asSequence(), start, previous) ?: return null
        if (decision.action == Action.REFUSED || decision.scope != source) return null
        val messages = rows.filter { it.str("event_type") in OrbConversationHistory.eventTypes }
        if (!compatible(events, messages) || !compatible(history, messages)) return null
        return Anchor(page, start)
    }

    fun rejected() = Delivery(refused)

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
            delivered.addAll(incoming)
            decision = observe(account, id, page, rows.asSequence(), cursor, prior) ?: return denied
            if (!exact && !decision.commit) return denied
            if (exact) break
        }
        if (!current()) return null
        if (decision.action == Action.FETCH_PAGE || decision.action == Action.FETCH_BODY) {
            return Delivery(observe(account, id, page, rows.asSequence(), cursor, prior, exhausted = true) ?: refused)
        }
        if (decision.action != Action.COMPLETE) return Delivery(decision)
        val body = rows.singleOrNull { number(it.raw["sequence"]) == target } ?: return denied
        if (number(body.raw["id"]) == null) return denied
        if (delivered.none { it === body }) delivered.add(body)
        if (!compatible(events, delivered) || !compatible(history, delivered)) return denied
        return Delivery(decision.copy(body = body), delivered)
    }
}
