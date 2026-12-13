package sh.sandboxed.dashboard.orb

/** Evidence for the shadow comparison only. Never persist this as a history cursor. */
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

    data class Observation(val scope: Scope?, val through: ULong, val action: Action, val commit: Boolean)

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

    private fun preview(row: OrbRow): Boolean {
        val meta = row.dict("metadata")
        val evidence = OrbJSON.dict(meta?.get("completion_evidence"))
        return evidence?.get("classification_source") == "partial_turn_interrupted" ||
            listOf("partial", "truncated", "inbox_preview").any {
                (row.raw[it] ?: false) != false || (meta?.get(it) ?: false) != false
            }
    }

    fun observe(
        account: String,
        missionId: String,
        page: OrbDict,
        rows: Sequence<OrbRow>,
        since: Long?,
        previous: Observation?,
    ): Observation? {
        val raw = page["recovery"] ?: return null
        val ref = OrbJSON.dict(raw) ?: return refused
        val mission = OrbJSON.dict(page["mission"]) ?: return refused
        if (number(page["protocol"]) != 1uL || number(ref["version"]) != 1uL ||
            ref["mission"] != missionId || mission["id"] != missionId || ref["projection"] != "events" ||
            (page["reset"] ?: false) != false
        ) return refused
        val epoch = word(ref["epoch"])?.takeIf { it > 0uL } ?: return refused
        val generation = word(ref["generation"])?.takeIf { it > 0uL } ?: return refused
        if (number(mission["run_generation"]) != generation) return refused
        val job = (ref["job"] as? String)?.takeIf { it.isNotEmpty() } ?: return refused
        val scope = Scope(account, missionId, epoch, generation, job, "events")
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
            meta?.get("answer_job") == job && (meta["success"] ?: true) == true &&
            !preview(row) && !(row.raw["content"] as? String).isNullOrEmpty()
        if (!OrbKernel.nativeLoaded) return refused
        // Every correction has a fresh sequence. Pass the bit pattern to JNI
        // even for values above Long.MAX_VALUE, as required by the UInt64 ABI.
        val seq = if (found) message.toLong() else 0L
        val code = try {
            OrbKernel.orbRecoverAnswerStep(
                1, 1, kind, 0, start.toLong(), after.toLong(), through.toLong(),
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
}
