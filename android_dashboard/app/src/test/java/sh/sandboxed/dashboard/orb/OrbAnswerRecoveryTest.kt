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

    private val saved = body.raw + ("id" to 12)
    private fun delivery(from: Int, end: Int, rows: List<OrbDict>, patch: OrbDict = emptyMap()) =
        page + mapOf(
            "events" to rows, "page_max_seq" to end,
            "recovery" to (ref + mapOf("after" to from.toString(), "through" to end.toString()) + patch)
        )

    @Test
    fun exactReadDoesNotAdvanceTheRangeOrReplaceAnImmutableConflict() = kotlinx.coroutines.runBlocking {
        val preview = OrbRow(saved + mapOf("content" to "Checking", "inbox_preview" to true))
        val calls = mutableListOf<Pair<Long, Int>>()
        val result = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 84, emptyList()), null, null, listOf(preview), emptyList(), { true }
        ) { after, limit ->
            calls.add(after to limit)
            if (limit == 1) delivery(92, 93, listOf(saved)) else delivery(84, 94, emptyList())
        }!!
        assertEquals(listOf(84L to 150, 92L to 1), calls)
        assertEquals(Action.COMPLETE, result.observation.action)
        assertEquals(94uL, result.observation.through)
        assertEquals(saved, result.rows.single().raw)
        val replay = OrbAnswerRecovery.recover(
            "account", "m", delivery(94, 94, emptyList()), 94, result.observation,
            result.rows, emptyList(), { true }
        ) { _, _ -> error("same witness must not refetch") }!!
        assertEquals(Action.COMPLETE, replay.observation.action)
        assertEquals(false, replay.observation.commit)
        val restored = OrbAnswerRecovery.recover(
            "account", "m", delivery(94, 94, emptyList()), 94, result.observation,
            listOf(OrbRow(saved)), emptyList(), { true }
        ) { _, _ -> null }
        assertEquals(Action.RETRY, restored?.observation?.action)
        val conflict = OrbRow(saved + ("content" to "immutable"))
        for (exact in listOf(true, false)) {
            val rejected = OrbAnswerRecovery.recover(
                "account", "m", delivery(0, if (exact) 94 else 84, emptyList()), null, null,
                emptyList(), listOf(conflict), { true }
            ) { _, _ -> if (exact) delivery(92, 93, listOf(saved)) else delivery(84, 94, listOf(saved)) }!!
            assertEquals(true, rejected.incomplete)
            assertEquals(emptyList<OrbRow>(), rejected.rows)
        }
    }

    @Test
    fun staleBodyAndStaleRangeNeverPublishRows() = kotlinx.coroutines.runBlocking {
        for (patch in listOf(
            mapOf("job" to "other"), mapOf("generation" to "6"), mapOf("epoch" to "7"),
            mapOf("version" to 2), mapOf("after" to "3"), mapOf("message" to "92"),
            mapOf("terminal" to "96"), mapOf("projection" to "history"), mapOf("outcome" to "failed")
        )) {
            for (exact in listOf(true, false)) {
                val result = OrbAnswerRecovery.recover(
                    "account", "m", delivery(0, if (exact) 94 else 84, emptyList()), null, null,
                    emptyList(), emptyList(), { true }
                ) { _, _ ->
                    if (exact) delivery(92, 93, listOf(saved), patch) else delivery(84, 94, listOf(saved), patch)
                }!!
                assertEquals(true, result.incomplete)
                assertEquals(emptyList<OrbRow>(), result.rows)
            }
        }
        var active = true
        val late = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, emptyList()), null, null, emptyList(), emptyList(), { active }
        ) { _, _ -> active = false; delivery(92, 93, listOf(saved)) }
        assertNull(late)
        val stale = OrbAnswerRecovery.recover(
            "other", "m", delivery(84, 94, emptyList()), 84, first, emptyList(), emptyList(), { true }
        ) { _, _ -> error("stale account must not fetch") }
        assertEquals(Action.REFUSED, stale?.observation?.action)
    }

    @Test
    fun oneMissionOnlyAndImmediateRollback() {
        val dir = java.nio.file.Files.createTempDirectory("orb-recovery").toFile()
        val flag = java.io.File(dir, "answer-recovery-canary")
        try {
            assertEquals(false, OrbAnswerRecovery.enabled(dir, "m"))
            flag.writeText("m\n")
            assertEquals(false, OrbAnswerRecovery.enabled(dir, "other"))
            assertEquals(true, OrbAnswerRecovery.enabled(dir, "m"))
            flag.delete()
            assertEquals(false, OrbAnswerRecovery.enabled(dir, "m"))
        } finally {
            flag.delete()
            dir.delete()
        }
    }

    @Test
    fun boundedFailureAndFreshRetry() = kotlinx.coroutines.runBlocking {
        var requests = 0
        val stalled = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 84, emptyList()), null, null, emptyList(), emptyList(), { true }
        ) { after, _ ->
            requests++
            delivery(after.toInt(), after.toInt() + 1, emptyList())
        }!!
        assertEquals(3, requests)
        assertEquals(Action.RETRY, stalled.observation.action)
        assertEquals(emptyList<OrbRow>(), stalled.rows)
        for (bad in listOf(
            saved + ("truncated" to true),
            saved + ("metadata" to metadata + ("inbox_preview" to true)),
            saved + ("metadata" to metadata + ("answer_job" to "old")),
            saved + ("metadata" to metadata + ("completion_evidence" to mapOf("classification_source" to "partial_turn_interrupted")))
        )) {
            val result = OrbAnswerRecovery.recover(
                "account", "m", delivery(0, 94, emptyList()), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> delivery(92, 93, listOf(bad)) }!!
            assertEquals(Action.RETRY, result.observation.action)
            assertEquals(emptyList<OrbRow>(), result.rows)
        }
        val fresh = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, listOf(saved)), null, stalled.observation, emptyList(), emptyList(), { true }
        ) { _, _ -> error("body already present") }
        assertEquals(Action.COMPLETE, fresh?.observation?.action)
        assertNull(OrbAnswerRecovery.recover(
            "account", "m", page - "recovery", null, null, emptyList(), emptyList(), { true }
        ) { _, _ -> error("legacy server") })
    }

    @Test
    fun diskOrPreterminalCursorReanchorsOnceBeforeMerging() = kotlinx.coroutines.runBlocking {
        val preterminal = OrbAnswerRecovery.observe("account", "m", page - "recovery", emptySequence(), null, null)
        assertNull(preterminal)
        var requests = 0
        val initial = delivery(84, 94, listOf(saved))
        val anchor = OrbAnswerRecovery.anchor(
            "account", "m", initial, 84, preterminal, emptyList(), emptyList(), { true }
        ) {
            requests++
            delivery(0, 94, listOf(saved))
        }!!
        assertNull(anchor.since)
        assertEquals(1, requests)
        val answer = OrbAnswerRecovery.recover(
            "account", "m", anchor.page, anchor.since, preterminal, emptyList(), emptyList(),
            { true }, reanchored = true
        ) { _, _ -> error("fresh answer already present") }!!
        assertEquals(Action.COMPLETE, answer.observation.action)
        assertEquals(94uL, answer.observation.through)
        assertEquals(saved, answer.rows.single().raw)
        val known = OrbAnswerRecovery.anchor(
            "account", "m", initial, 84, first, emptyList(), emptyList(), { true }
        ) { error("already attested") }
        assertEquals(84L, known?.since)
        val legacy = OrbAnswerRecovery.anchor(
            "account", "m", initial - "recovery", 84, null, emptyList(), emptyList(), { true }
        ) { error("legacy server") }
        assertEquals(84L, legacy?.since)
    }

    @Test
    fun reanchorDoesNotAuthorizeStaleRepliesOrOverwriteImmutableRows() = kotlinx.coroutines.runBlocking {
        val initial = delivery(84, 94, listOf(saved))
        val conflict = OrbRow(saved + ("content" to "earlier immutable row"))
        val rejected = OrbAnswerRecovery.anchor(
            "account", "m", initial, 84, first, listOf(conflict), emptyList(), { true }
        ) { error("immutable conflict is not missing coverage") }
        assertNull(rejected)
        for (changed in listOf(
            mapOf("job" to "other"), mapOf("epoch" to "7"), mapOf("generation" to "6"),
            mapOf("message" to "92"), mapOf("terminal" to "96"), mapOf("after" to "84")
        )) {
            val result = OrbAnswerRecovery.anchor(
                "account", "m", initial, 84, null, emptyList(), emptyList(), { true }
            ) { delivery(0, 94, listOf(saved), changed) }
            assertNull(result)
        }
        assertNull(OrbAnswerRecovery.anchor(
            "account", "m", initial, 84, null, emptyList(), listOf(conflict), { true }
        ) { delivery(0, 94, listOf(saved)) })
        var active = true
        assertNull(OrbAnswerRecovery.anchor(
            "account", "m", initial, 84, null, emptyList(), emptyList(), { active }
        ) { active = false; delivery(0, 94, listOf(saved)) })
        assertNull(OrbAnswerRecovery.anchor(
            "other", "m", initial, 84, first, emptyList(), emptyList(), { true }
        ) { error("wrong account") })
    }

    @Test
    fun freshTailConsumesOneOfTheThreeReadAttempts() = kotlinx.coroutines.runBlocking {
        var requests = 0
        val anchor = OrbAnswerRecovery.anchor(
            "account", "m", delivery(84, 84, emptyList()), 84, null, emptyList(), emptyList(), { true }
        ) { requests++; delivery(0, 84, emptyList()) }!!
        val result = OrbAnswerRecovery.recover(
            "account", "m", anchor.page, anchor.since, null, emptyList(), emptyList(), { true }, reanchored = true
        ) { after, _ ->
            requests++
            delivery(after.toInt(), after.toInt() + 1, emptyList())
        }!!
        assertEquals(3, requests)
        assertEquals(Action.RETRY, result.observation.action)
        assertEquals(emptyList<OrbRow>(), result.rows)
    }
}
