package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import sh.sandboxed.dashboard.orb.OrbAnswerRecovery.Action

class OrbAnswerRecoveryTest {
    private val ref = mapOf(
        "version" to 1, "mission" to "m", "job" to "j", "projection" to "events",
        "epoch" to "9007199254740993", "generation" to "5", "after" to "0", "through" to "84",
        "terminal" to "94", "message" to "93", "outcome" to "text"
    )
    private val page = mapOf(
        "protocol" to 1, "mission" to mapOf("id" to "m", "run_generation" to 5),
        "recovery" to ref, "page_max_seq" to 84
    )
    private val suffix = ref + mapOf("after" to "84", "through" to "94")
    private val metadata = mapOf("answer_generation" to "5", "answer_job" to "j")
    private val body = OrbRow(
        mapOf("mission_id" to "m", "sequence" to 93, "event_type" to "assistant_message",
              "content" to "saved", "metadata" to metadata)
    )
    private val first = OrbAnswerRecovery.observe("account", "m", page, sequenceOf(body), null, null)

    private fun resume(rows: Sequence<OrbRow>, patch: OrbDict = emptyMap()) =
        OrbAnswerRecovery.observe(
            "account", "m", page + mapOf("recovery" to (suffix + patch), "page_max_seq" to 94),
            rows, 84, first
        )!!

    @Test
    fun earlyNoticeThenRecovery() {
        assertEquals(Action.FETCH_PAGE, first?.action)
        assertEquals(Action.FETCH_BODY, resume(emptySequence()).action)
        assertEquals(Action.COMPLETE, resume(sequenceOf(body)).action)
        assertEquals(true, resume(sequenceOf(body)).commit)
        assertEquals(Action.REFUSED, resume(sequenceOf(body, body)).action)
        for (patch in listOf(
            mapOf("answer_generation" to "4"), mapOf("answer_job" to "old"),
            mapOf("success" to false), mapOf("success" to "true"),
            mapOf("completion_evidence" to mapOf("classification_source" to "partial_turn_interrupted"))
        )) {
            val row = OrbRow(body.raw + ("metadata" to metadata + patch))
            assertEquals(Action.FETCH_BODY, resume(sequenceOf(row)).action)
        }
    }

    @Test
    fun incompleteBodiesRequireAnotherFetch() {
        for (marker in listOf("partial", "truncated", "inbox_preview")) {
            for (atTop in listOf(true, false)) {
                fun marked(value: Any) = OrbRow(body.raw + if (atTop) {
                    marker to value
                } else {
                    "metadata" to (metadata + (marker to value))
                })
                val location = if (atTop) marker else "metadata.$marker"
                assertEquals(location, Action.FETCH_BODY, resume(sequenceOf(marked(true))).action)
                assertEquals(location, Action.FETCH_BODY, resume(sequenceOf(marked("true"))).action)
                assertEquals(location, Action.COMPLETE, resume(sequenceOf(marked(false))).action)
            }
        }
    }

    @Test
    fun bindingAndLegacyBehavior() {
        assertNull(OrbAnswerRecovery.observe("account", "m", page - "recovery", emptySequence(), null, null))
        for (patch in listOf(
            mapOf("version" to 2), mapOf("epoch" to "9007199254740992"), mapOf("job" to "new"),
            mapOf("generation" to "6"), mapOf("after" to "86"), mapOf("projection" to "spine"),
            mapOf("message" to "18446744073709551616"), mapOf("outcome" to "incomplete"),
            mapOf("mission" to "other"), mapOf("message" to "093"), mapOf("terminal" to 94.0)
        )) {
            val obs = resume(sequenceOf(body), patch)
            assertEquals(Action.REFUSED, obs.action)
            assertEquals(false, obs.commit)
        }
        for ((wire, action) in mapOf(
            "no_output" to Action.NO_OUTPUT, "failed" to Action.FAILED, "cancelled" to Action.CANCELLED
        )) {
            assertEquals(action, resume(emptySequence(), mapOf("outcome" to wire, "message" to null)).action)
        }
    }
}
