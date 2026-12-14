package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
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
        mapOf("id" to 12, "mission_id" to "m", "sequence" to 93, "event_type" to "assistant_message",
              "content" to "saved", "metadata" to metadata)
    )
    private val first = OrbAnswerRecovery.observe("account", "m", page, sequenceOf(body), null, null)

    private fun resume(rows: Sequence<OrbRow>, patch: OrbDict = emptyMap()) =
        OrbAnswerRecovery.observe(
            "account", "m", page + mapOf("recovery" to (suffix + patch), "page_max_seq" to 94),
            rows, 84, first
        )!!

    @Test
    fun successRequiresEverySuppliedCopyInRecoveryAndOrdinaryHistory() = kotlinx.coroutines.runBlocking {
        suspend fun matches(old: OrbDict, incoming: OrbDict, history: Boolean = false): Boolean {
            val rows = listOf(OrbRow(old))
            return OrbAnswerRecovery.anchor(
                "account", "m", delivery(0, 94, listOf(incoming)), null, null,
                if (history) emptyList() else rows, if (history) rows else emptyList(), { true }
            ) { error("no reanchor") } != null
        }
        val projection = (saved - setOf("event_type", "metadata", "id")) + ("role" to "assistant")
        for (top in listOf(null, true, false, "true", 1)) {
            for (nested in listOf(null, true, false, "false", 0)) {
                val label = OrbJSON.stringify(listOf(top, nested))
                val raw = saved + mapOf("success" to top, "metadata" to metadata + ("success" to nested))
                val row = OrbRow(raw)
                val success = (top == null || top == true) && (nested == null || nested == true)
                assertEquals(label, if (success) Action.COMPLETE else Action.FETCH_BODY, resume(sequenceOf(row)).action)
                assertEquals(label, success, OrbConversationHistory.merge(emptyList(), listOf(row)).isNotEmpty())
                assertEquals(label, success, OrbConversationHistory.visible(listOf(row)).isNotEmpty())
                assertEquals(label, success, OrbTurnText.rows(listOf(row)).single().success)
                val timeline = OrbTimelineBuilder.build(emptyList(), listOf(row), "", false, null)
                assertEquals(label, success, timeline.any { it is OrbTurn.Assistant && it.text == "saved" })
                assertEquals(label, success, matches(saved, raw))
                assertEquals(label, success, matches(raw, saved))
                assertEquals(label, success, matches(projection, raw, history = true))
            }
        }
        val failed = saved + ("success" to false)
        assertEquals(true, matches(failed, saved + ("metadata" to metadata + ("success" to false))))
        assertEquals(false, matches(failed, failed + ("metadata" to metadata + ("success" to true))))
        val malformed = saved + ("success" to "false")
        assertEquals(false, matches(malformed, malformed))
    }

    @Test
    fun shadowRetainsOnlyTheExactCheckedRowWithoutAuthorizingDelivery() {
        val checked = OrbRow(body.raw.toMap())
        val shadow = resume(sequenceOf(checked))
        assertEquals(Action.COMPLETE, shadow.action)
        assertSame(checked, shadow.checkedRow)
        assertNull(shadow.body)
        assertEquals(false, shadow.resumable)
        assertNull(OrbAnswerRecovery.requestCursor("account", "m", shadow, 94, false))
        assertNull(OrbAnswerRecovery.checkpoint(
            "account", "m", emptyList(), listOf(checked), OrbAnswerRecovery.Delivery(shadow)
        ))
        assertNull(first!!.checkedRow) // The body alone cannot attest an unseen terminal.
        assertNull(resume(emptySequence()).checkedRow)
        assertNull(resume(sequenceOf(checked, body)).checkedRow)
        assertNull(resume(sequenceOf(checked), mapOf("job" to "other")).checkedRow)
        for (marker in listOf("partial", "truncated", "inbox_preview")) {
            assertNull(resume(sequenceOf(OrbRow(body.raw + (marker to true)))).checkedRow)
        }
        val replay = delivery(94, 94, emptyList())
        assertNull(OrbAnswerRecovery.observe("account", "m", replay, emptySequence(), 94, shadow)!!.checkedRow)
    }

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

    private val saved = body.raw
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
        assertSame(result.rows.single(), result.observation.checkedRow)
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
    @Test
    fun wireIdentifiersAreExactAndRequiredForCompletion() {
        assertEquals(Action.FETCH_BODY, resume(sequenceOf(OrbRow(saved - "id"))).action)
        for (invalid in listOf(null, "12", 12.0, -1)) {
            val row = OrbRow(saved + ("id" to invalid))
            assertEquals(Action.FETCH_BODY, resume(sequenceOf(row)).action)
        }
        for (id in listOf(null, "event", " event ")) {
            assertEquals(Action.COMPLETE, resume(sequenceOf(OrbRow(saved + ("event_id" to id)))).action)
        }
        assertEquals(Action.FETCH_BODY, resume(sequenceOf(OrbRow(saved + ("event_id" to 12)))).action)
        for (blank in listOf("", " \t", "\n")) {
            assertEquals(Action.REFUSED, OrbAnswerRecovery.observe(blank, "m", page, emptySequence(), null, null)?.action)
            val same = page + mapOf(
                "mission" to mapOf("id" to blank, "run_generation" to 5),
                "recovery" to (ref + ("mission" to blank))
            )
            assertEquals(Action.REFUSED, OrbAnswerRecovery.observe("account", blank, same, emptySequence(), null, null)?.action)
        }
        for (job in listOf("", " \t", "\n")) {
            val invalid = delivery(0, 94, emptyList(), mapOf("job" to job))
            assertEquals(Action.REFUSED, OrbAnswerRecovery.observe("account", "m", invalid, emptySequence(), null, null)?.action)
        }
        val opaque = delivery(0, 94, emptyList(), mapOf("job" to " j "))
        assertEquals(Action.FETCH_BODY, OrbAnswerRecovery.observe("account", "m", opaque, sequenceOf(body), null, null)?.action)
        val same = OrbRow(saved + ("metadata" to metadata + ("answer_job" to " j ")))
        assertEquals(Action.COMPLETE, OrbAnswerRecovery.observe("account", "m", opaque, sequenceOf(same), null, null)?.action)
    }

    @Test
    fun replayedPreviewPreservesKnownStorageIdentityAtBothMarkerLocations() = kotlinx.coroutines.runBlocking {
        val stored = saved + ("event_id" to "event")
        for (flag in listOf("partial", "truncated", "inbox_preview")) {
            for (top in listOf(true, false)) {
                val marker = if (top) mapOf(flag to true) else mapOf("metadata" to metadata + (flag to true))
                val preview = stored + marker + ("content" to "Checking")
                suspend fun read(exact: OrbDict): OrbAnswerRecovery.Delivery {
                    val calls = mutableListOf<Pair<Long, Int>>()
                    val recovered = OrbAnswerRecovery.recover(
                        "account", "m", delivery(0, 84, emptyList()), null, null, emptyList(), emptyList(), { true }
                    ) { after, limit ->
                        calls.add(after to limit)
                        if (limit == 1) delivery(92, 93, listOf(exact)) else delivery(84, 94, listOf(preview))
                    }!!
                    assertEquals(listOf(84L to 150, 92L to 1), calls)
                    return recovered
                }
                val accepted = read(stored + ("id" to 12L))
                assertEquals(Action.COMPLETE, accepted.observation.action)
                assertEquals("saved", accepted.rows.single().raw["content"])
                for (other in listOf("id" to 13, "event_id" to "other", "event_id" to null, "event_id" to " event ")) {
                    val conflict = read(stored + other)
                    assertEquals(Action.REFUSED, conflict.observation.action)
                    assertEquals(emptyList<OrbRow>(), conflict.rows)
                }
            }
        }
    }

    @Test
    fun unknownEventIdCanBeFilledButMalformedFlagsCannotExcuseAConflict() = kotlinx.coroutines.runBlocking {
        val known = saved + ("event_id" to "assigned")
        val page = delivery(0, 94, listOf(known))
        for (marker in listOf(true, "true", 1)) {
            val old = OrbRow(saved + mapOf("content" to "Checking", "event_id" to null, "partial" to marker))
            val anchor = OrbAnswerRecovery.anchor(
                "account", "m", page, null, null, emptyList(), listOf(old), { true }
            ) { error("no extra page needed") }
            assertEquals(marker == true, anchor != null)
        }
    }

    @Test
    fun immutableIdentityFollowsBothWireLocations() = kotlinx.coroutines.runBlocking {
        suspend fun accepts(old: OrbDict, incoming: OrbDict, history: Boolean = false): Boolean {
            val rows = listOf(OrbRow(old))
            return OrbAnswerRecovery.anchor(
                "account", "m", delivery(0, 94, listOf(incoming)), null, null,
                if (history) emptyList() else rows, if (history) rows else emptyList(), { true }
            ) { error("no reanchor") } != null
        }
        for ((key, pair) in mapOf("revision" to (1 to 2), "bubble_id" to ("a" to "b"))) {
            fun copies(value: Any) = listOf(
                saved + (key to value),
                saved + ("metadata" to metadata + (key to value)),
            )
            val conflict = saved + (key to pair.first) + ("metadata" to metadata + (key to pair.second))
            assertEquals(key, false, accepts(conflict, conflict))
            for (old in copies(pair.first)) {
                for (other in copies(pair.second)) assertEquals(key, false, accepts(old, other))
                for (same in copies(pair.first)) assertEquals(key, true, accepts(old, same))
                assertEquals(key, false, accepts(saved, old))
                assertEquals(key, false, accepts(old, saved))
            }
        }
        Unit
    }

    @Test
    fun historyPreservesTopLevelIdentityAndReplaysDefaults() = kotlinx.coroutines.runBlocking {
        for (incoming in listOf(saved + mapOf("revision" to 3, "bubble_id" to "b"), saved)) {
            val merged = OrbConversationHistory.merge(emptyList(), listOf(OrbRow(incoming))).single().raw
            assertEquals(incoming["revision"] ?: 0, merged["revision"])
            assertEquals(incoming["bubble_id"] ?: "text_delta_latest", merged["bubble_id"])
            for (old in listOf(merged, merged - setOf("event_type", "metadata", "id"))) {
                suspend fun accepts(row: OrbDict) = OrbAnswerRecovery.anchor(
                    "account", "m", delivery(0, 94, listOf(incoming)), null, null,
                    emptyList(), listOf(OrbRow(row)), { true }
                ) { error("no reanchor") } != null
                assertEquals(true, accepts(old))
                if (incoming == saved) assertEquals(true, accepts(old - setOf("revision", "bubble_id")))
                assertEquals(false, accepts(old + ("revision" to 9)))
                assertEquals(false, accepts(old + ("bubble_id" to "other")))
            }
        }
        Unit
    }

    @Test
    fun immutableRowsCannotChangeMeaningOrBecomePreviews() = kotlinx.coroutines.runBlocking {
        val original = saved + ("event_id" to "event")
        for (different in listOf(
            original + ("event_id" to "other"),
            original + ("partial" to "true"),
            original + ("truncated" to true),
            original + ("metadata" to metadata + ("inbox_preview" to true)),
            original + ("metadata" to metadata + ("success" to false)),
            original + ("metadata" to metadata + ("bubble_id" to "other")),
            original + ("metadata" to metadata + ("revision" to 2))
        )) {
            val result = OrbAnswerRecovery.anchor(
                "account", "m", delivery(0, 94, listOf(different)), null, null,
                listOf(OrbRow(original)), emptyList(), { true }
            ) { error("not missing prior coverage") }
            assertNull(result)
        }
    }


    @Test
    fun budgetExhaustionKeepsValidatedSuffixAndChecksEveryConflict() = kotlinx.coroutines.runBlocking {
        fun event(seq: Int) = saved + mapOf("sequence" to seq, "id" to seq, "content" to "step $seq")
        suspend fun run(history: List<OrbRow>) = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 84, emptyList()), null, null, emptyList(), history, { true }
        ) { after, _ ->
            val end = after.toInt() + 2
            delivery(after.toInt(), end, listOf(event(end - 1), event(end)))
        }!!
        val result = run(listOf(OrbRow(event(99))))
        assertEquals(Action.RETRY, result.observation.action)
        assertEquals(90uL, result.observation.through)
        assertEquals((85..90).toList(), result.rows.map { it.int("sequence") })
        val later = listOf(OrbRow(event(99)))
        assertEquals(later, OrbConversationHistory.merge(later, result.rows))
        val merged = OrbConversationHistory.merge(later, result.rows, covered = true)
        assertEquals((85..90).toList() + 99, merged.map { it.int("sequence") })
        for (retry in listOf(false, true)) {
            val cursor = OrbAnswerRecovery.requestCursor("account", "m", result.observation, 99, retry)
            assertEquals(90L, cursor)
            val resumed = OrbAnswerRecovery.recover(
                "account", "m", delivery(90, 94, listOf(saved)), cursor, result.observation,
                result.rows, emptyList(), { true }
            ) { _, _ -> error("already covered") }!!
            assertEquals(Action.COMPLETE, resumed.observation.action)
            assertEquals(94uL, resumed.observation.through)
        }
        assertNull(OrbAnswerRecovery.requestCursor("other", "m", result.observation, 99, true))
        assertNull(OrbAnswerRecovery.requestCursor("account", "other", result.observation, 99, false))
        assertNull(OrbAnswerRecovery.requestCursor("account", "m", null, 99, true))
        assertNull(OrbAnswerRecovery.requestCursor("account", "m", first, 99, false))
        assertEquals(99L, OrbAnswerRecovery.requestCursor("account", "m", null, 99, false))
        val conflict = run(listOf(OrbRow(event(87) + ("content" to "live"))))
        assertEquals(Action.REFUSED, conflict.observation.action)
        assertEquals(emptyList<OrbRow>(), conflict.rows)
    }

    @Test
    fun unsuccessfulExactReadCannotDropCoveredPagesOrPublishBadBody() = kotlinx.coroutines.runBlocking {
        val earlier = saved + mapOf("sequence" to 89, "id" to 9, "content" to "earlier")
        val retry = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 84, emptyList()), null, null, emptyList(), emptyList(), { true }
        ) { _, limit ->
            if (limit == 1) delivery(92, 93, listOf(saved + ("truncated" to true)))
            else delivery(84, 94, listOf(earlier))
        }!!
        assertEquals(Action.RETRY, retry.observation.action)
        assertEquals(94uL, retry.observation.through)
        assertEquals(listOf(earlier), retry.rows.map { it.raw })
    }

    @Test
    fun interruptedOrForeignSuffixNeverCommitsPartialResults() = kotlinx.coroutines.runBlocking {
        for (cancel in listOf(true, false)) {
            var active = true
            val result = OrbAnswerRecovery.recover(
                "account", "m", delivery(0, 84, emptyList()), null, null, emptyList(), emptyList(), { active }
            ) { after, _ ->
                if (after == 84L) delivery(84, 85, listOf(saved + ("sequence" to 85)))
                else {
                    active = !cancel
                    delivery(85, 94, listOf(saved + ("mission_id" to "other")))
                }
            }
            if (cancel) assertNull(result)
            else {
                assertEquals(Action.REFUSED, result?.observation?.action)
                assertEquals(emptyList<OrbRow>(), result?.rows)
            }
        }
    }

    @Test
    fun coldRestartRequiresNewAttestationAndPreservesLegacyRows() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "checkpoint-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> error("already covered") }!!
            val snapshot = OrbReadCache.loadRows(key)
            assertEquals(false, OrbReadCache.hasRowsInMemory(key))
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", snapshot, result.rows, result) { true })
            OrbReadCache.clearMemory()
            val wire = OrbDisk.read(key)
            val rows = OrbReadCache.loadRows(key)
            assertEquals(listOf(saved), OrbJSON.dictList(wire)) // Legacy readers ignore the trailer.
            assertEquals(listOf(saved), rows.map { it.raw })
            val prior = OrbAnswerRecovery.restore(account, "m", rows, wire)!!
            assertEquals(Action.RETRY, prior.action)
            assertNull(prior.body)
            assertNull(prior.checkedRow)
            assertEquals(94L, OrbAnswerRecovery.requestCursor(account, "m", prior, 99, true))
            for (patch in listOf(mapOf("job" to "other"), mapOf("terminal" to "95"), mapOf("epoch" to "7"))) {
                assertNull(OrbAnswerRecovery.anchor(
                    account, "m", delivery(94, 94, emptyList(), patch), 94, prior, rows, emptyList(), { true }
                ) { error("different scope") })
            }
            val replay = OrbAnswerRecovery.recover(
                account, "m", delivery(94, 94, emptyList()), 94, prior, rows, emptyList(), { true }
            ) { after, limit ->
                assertEquals(92L, after)
                assertEquals(1, limit)
                delivery(92, 93, listOf(saved))
            }!!
            assertEquals(Action.COMPLETE, replay.observation.action)
            assertNull(OrbAnswerRecovery.restore(account, "m", rows, listOf(saved)))
            assertNull(OrbAnswerRecovery.restore("other", "m", rows, wire))
            assertNull(OrbAnswerRecovery.restore(account, "other", rows, wire))
            assertNull(OrbAnswerRecovery.restore(account, "m", emptyList(), wire))
            assertNull(OrbAnswerRecovery.restore(account, "m", listOf(OrbRow(saved + ("id" to 13))), wire))
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    @Test
    fun acceptedCheckpointSupersedesEvictedOrdinaryWriteAfterReload() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "checkpoint-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> error("already covered") }!!
            OrbReadCache.saveRows(key, result.rows, debounceMs = 60_000)
            val old = rowWriterJob(key)!!
            repeat(OrbReadCache.MAX_ROW_KEYS) { OrbReadCache.saveRowsMemoryOnly("other_$it", emptyList()) }
            assertEquals(false, OrbReadCache.hasRowsInMemory(key))
            val expected = OrbReadCache.loadRows(key)
            assertEquals(listOf(saved), expected.map { it.raw })
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", expected, result.rows, result) { true })
            OrbReadCache.flushPendingWrites()
            old.join()
            // A second load started on a cold empty cache before this commit.
            // Eviction of the now durable checkpoint must not revive its CAS.
            repeat(OrbReadCache.MAX_ROW_KEYS) { OrbReadCache.saveRowsMemoryOnly("other_$it", emptyList()) }
            assertEquals(false, OrbReadCache.hasRowsInMemory(key))
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", emptyList(), result.rows, result) { true })
            OrbReadCache.clearMemory()
            val wire = OrbDisk.read(key)
            val rows = OrbReadCache.loadRows(key)
            assertEquals(Action.RETRY, OrbAnswerRecovery.restore(account, "m", rows, wire)?.action)
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    @Test
    fun interruptedOrSupersededCommitLeavesOldCursorWithOldRows() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "checkpoint-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 84, emptyList()), null, null, emptyList(), emptyList(), { true }
            ) { after, _ ->
                val end = after.toInt() + 2
                delivery(after.toInt(), end, listOf(saved + mapOf("sequence" to end, "id" to end)))
            }!!
            val expected = OrbReadCache.readMemoryRows(key)
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", expected, result.rows, result) { true })
            val newer = OrbAnswerRecovery.recover(
                account, "m", delivery(90, 94, listOf(saved)), 90, result.observation, result.rows, emptyList(), { true }
            ) { _, _ -> error("covered") }!!
            val mixed = result.rows + newer.rows
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", expected, mixed, newer) { true })
            val current = OrbReadCache.readMemoryRows(key)
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", current, mixed, newer) { false })
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", current, current, newer) { true })
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", current, result.rows.drop(1), result) { true })
            val later = listOf(OrbRow(saved + mapOf("id" to 99, "sequence" to 99)))
            assertNull(OrbAnswerRecovery.checkpoint(account, "m", later, result.rows, result))
            assertEquals(false, OrbDisk.writeScoped(key, emptyList<Any>(), account) { false })
            assertEquals(false, OrbDisk.writeScoped(key, emptyList<Any>(), "wrong") { rename -> rename() })
            OrbReadCache.clearMemory()
            val rows = OrbReadCache.loadRows(key)
            assertEquals(listOf(86, 88, 90), rows.map { it.int("sequence") })
            val restored = OrbAnswerRecovery.restore(account, "m", rows, OrbDisk.read(key))!!
            assertEquals(90uL, restored.through)
            assertEquals(Action.RETRY, restored.action)
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }
    @Test
    fun malformedIncomingPreviewCannotPoisonRetainedRows() = kotlinx.coroutines.runBlocking {
        val old = OrbRow(saved + mapOf("partial" to true, "content" to "Checking"))
        for (marker in listOf("partial", "truncated", "inbox_preview")) {
            for (bad in listOf(saved + (marker to "true"), saved + ("metadata" to metadata + (marker to 1)))) {
                assertNull(OrbAnswerRecovery.anchor(
                    "account", "m", delivery(0, 94, listOf(bad)), null, null, listOf(old), emptyList(), { true }
                ) { error("no reanchor") })
                val rejected = OrbAnswerRecovery.recover(
                    "account", "m", delivery(0, 84, emptyList()), null, null, listOf(old), emptyList(), { true }
                ) { after, _ -> if (after == 84L) delivery(84, 94, listOf(bad)) else null }!!
                assertEquals(Action.REFUSED, rejected.observation.action)
                assertEquals(emptyList<OrbRow>(), rejected.rows)
            }
        }
        val valid = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, listOf(saved)), null, null, listOf(old), emptyList(), { true }
        ) { _, _ -> error("already complete") }!!
        assertEquals(Action.COMPLETE, valid.observation.action)
    }

    @Test
    fun restoredCursorReanchorsOnlyOnConfirmedNewerTurn() = kotlinx.coroutines.runBlocking {
        val old = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
        ) { _, _ -> error("already complete") }!!
        val wire = OrbAnswerRecovery.checkpoint("account", "m", emptyList(), old.rows, old)
        val restored = OrbAnswerRecovery.restore("account", "m", old.rows, wire)!!
        val newer = saved + mapOf("id" to 13, "sequence" to 96, "content" to "next",
            "metadata" to mapOf("answer_generation" to "6", "answer_job" to "next"))
        fun turn(after: Int, generation: Int = 6, job: String = "next") =
            delivery(after, 97, listOf(newer), mapOf("generation" to generation.toString(), "job" to job,
                "terminal" to "97", "message" to "96")) +
                ("mission" to mapOf("id" to "m", "run_generation" to generation))
        for (retry in listOf(false, true)) {
            val cursor = OrbAnswerRecovery.requestCursor("account", "m", restored, 94, retry)
            var calls = 0
            val anchored = OrbAnswerRecovery.anchor(
                "account", "m", turn(94), cursor, restored, old.rows, emptyList(), { true }
            ) { calls++; turn(0) }!!
            assertNull(anchored.since)
            assertEquals(1, calls)
            val result = OrbAnswerRecovery.recover(
                "account", "m", anchored.page, anchored.since, restored, old.rows, emptyList(), { true },
                reanchored = true
            ) { _, _ -> error("new body present") }!!
            assertEquals("next", result.observation.body?.raw?.get("content"))
        }
        assertNull(OrbAnswerRecovery.anchor(
            "account", "m", turn(94), 94, restored, old.rows, emptyList(), { true }
        ) { turn(0, job = "changed") })
        for (gen in listOf(4, 5)) {
            assertNull(OrbAnswerRecovery.anchor(
                "account", "m", turn(94, gen), 94, restored, old.rows, emptyList(), { true }
            ) { error("same or older generation") })
        }
    }

    @Test
    fun ineligibleCheckpointKeepsVerifiedRowsWithoutTrailer() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "volatile-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> error("already complete") }!!
            val pending = OrbRow(mapOf("mission_id" to "m", "id" to "pending:fixture"))
            for ((rows, accepted) in listOf(
                result.rows + pending to result,
                listOf(OrbRow(saved)) to result,
                result.rows to result.copy(covered = setOf(92, 93))
            )) {
                val expected = OrbReadCache.loadRows(key)
                assertEquals(false, OrbReadCache.commitAnswer(account, "m", expected, rows, accepted, allowRowsOnly = true) { false })
                assertEquals(true, OrbReadCache.commitAnswer(account, "m", expected, rows, accepted, allowRowsOnly = true) { true })
                rowWriterJob(key)?.join()
                assertEquals(listOf(saved), OrbDisk.read(key))
                assertEquals(Action.COMPLETE, accepted.observation.action)
                assertEquals(false, OrbReadCache.commitAnswer(account, "m", expected, rows, accepted, allowRowsOnly = true) { true })
            }
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }


    @Test
    fun evictedAnswerBaseUsesDiskIdentityBeforeFetching() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "snapshot-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> error("already complete") }!!
            OrbDisk.write(key, listOf(saved))
            OrbReadCache.loadRows(key)
            repeat(OrbReadCache.MAX_ROW_KEYS) { OrbReadCache.saveRowsMemoryOnly("other_$it", emptyList()) }
            val missed = OrbReadCache.readMemoryRows(key)
            assertEquals(emptyList<OrbRow>(), missed)
            val snapshot = OrbReadCache.answerBase("m")
            assertEquals(true, snapshot === OrbReadCache.loadRowsAsync(key))
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", missed, result.rows, result) { true })
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", snapshot, result.rows, result) { true })
            assertEquals(false, OrbReadCache.commitAnswer(account, "m", snapshot, result.rows, result) { true })
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    @Test
    fun repeatedRefusalsPreserveTrustedCursorAndNeverRewriteNewerRows() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "refused-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val trusted = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, emptyList(), emptyList(), { true }
            ) { _, _ -> error("already complete") }!!
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", emptyList(), trusted.rows, trusted) { true })
            OrbReadCache.clearMemory()
            val wire = OrbDisk.read(key)
            val rows = OrbReadCache.answerBase("m")
            val restored = OrbAnswerRecovery.restore(account, "m", rows, wire)!!
            var prior = restored
            var refused = 0
            fun publish(result: OrbAnswerRecovery.Delivery) {
                val accepted = OrbAnswerRecovery.forPublication(result) { refused++ } ?: return
                OrbReadCache.saveRows(key, rows)
                prior = accepted.observation
            }
            val stale = delivery(94, 94, emptyList(), mapOf("generation" to "4", "job" to "older")) +
                ("mission" to mapOf("id" to "m", "run_generation" to 4))
            repeat(2) { attempt ->
                val cursor = OrbAnswerRecovery.requestCursor(account, "m", prior, 94, retry = attempt > 0)
                assertEquals(94L, cursor)
                assertNull(OrbAnswerRecovery.anchor(
                    account, "m", stale, cursor, prior, rows, emptyList(), { true }
                ) { error("older generation cannot re-anchor") })
                publish(OrbAnswerRecovery.rejected())
                assertEquals(attempt + 1, refused)
                assertEquals(true, prior === restored)
                assertEquals(true, OrbReadCache.readMemoryRows(key) === rows)
                assertEquals(wire, OrbDisk.read(key))
            }

            // A second refusal path occurs inside the exact read, after a
            // concurrent stream writer published a newer snapshot.
            val newer = rows + OrbRow(saved + mapOf("id" to 13, "sequence" to 95, "content" to "newer"))
            val late = OrbAnswerRecovery.recover(
                account, "m", delivery(94, 94, emptyList()), 94, prior, rows, emptyList(), { true }
            ) { _, _ ->
                OrbReadCache.saveRows(key, newer, debounceMs = 60_000)
                delivery(92, 93, listOf(saved), mapOf("job" to "older"))
            }!!
            assertEquals(Action.REFUSED, late.observation.action)
            val writer = rowWriterJob(key)!!
            publish(late)
            assertEquals(3, refused)
            assertEquals(true, prior === restored)
            assertEquals(true, writer === rowWriterJob(key))
            assertEquals(wire, OrbDisk.read(key))
            OrbReadCache.flushPendingWrites()
            writer.join()
            assertEquals(newer.map { it.raw }, OrbDisk.read(key))
            assertEquals(true, OrbAnswerRecovery.forPublication(trusted) { error("accepted") } === trusted)
            assertNull(OrbAnswerRecovery.forPublication(null) { error("cancelled") })
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    @Test
    fun liveMessageCanAcquireItsDatabaseIdWithoutChangingIdentity() = kotlinx.coroutines.runBlocking {
        suspend fun recover(old: OrbRow, event: OrbDict) = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, listOf(event)), null, null, listOf(old),
            OrbConversationHistory.merge(emptyList(), listOf(old)), { true }
        ) { _, _ -> error("complete page") }!!
        val event = saved + ("event_id" to " event ")
        val old = OrbRow(event - "id")
        assertEquals(Action.COMPLETE, recover(old, event).observation.action)
        for (different in listOf(
            old.raw + ("id" to "12"), old.raw + ("id" to 93), old.raw + ("mission_id" to "foreign"),
            old.raw + ("event_id" to "event"), old.raw + ("content" to "other"),
            old.raw + ("partial" to 1), old.raw + ("metadata" to metadata + ("success" to false))
        )) assertEquals(Action.REFUSED, recover(OrbRow(different), event).observation.action)
        assertEquals(Action.FETCH_BODY, resume(sequenceOf(old)).action)
    }

    @Test
    fun reloadedLiveRowDoesNotBlockAuthoritativeAnswer() = kotlinx.coroutines.runBlocking {
        val live = OrbLiveEventReducer.streamFrameToStoredRow("m", "user_message",
            mapOf("sequence" to 91, "id" to "user", "content" to "question"))!!
        val copy = OrbRow(OrbJSON.dict(OrbJSON.parse(OrbJSON.stringify(live.raw)))!!)
        val persisted = OrbRow(live.raw + ("id" to 10))
        assertEquals(emptyList<OrbRow>(), OrbAnswerRecovery.liveOverlay(listOf(persisted), listOf(copy)))
        assertEquals(listOf(persisted), OrbAnswerRecovery.liveOverlay(listOf(copy), listOf(persisted)))
        assertEquals(listOf(copy), OrbAnswerRecovery.liveOverlay(emptyList(), listOf(copy)))
        val result = OrbAnswerRecovery.recover(
            "account", "m", delivery(0, 94, listOf(saved)), null, null, listOf(live), emptyList(), { true }
        ) { _, _ -> error("already covered") }!!
        assertEquals(Action.COMPLETE, result.observation.action)
        fun checkRow(row: OrbRow) = OrbAnswerRecovery.checkpoint(
            "account", "m", listOf(live), listOf(row) + result.rows, result, allowRowsOnly = true
        )
        assertEquals(true, checkRow(copy) != null)
        assertNull(checkRow(OrbRow(copy.raw + ("content" to "modified"))))
        assertNull(checkRow(OrbRow(copy.raw + ("event_id" to "different"))))
    }

    @Test
    fun multiplexFrameAndItsMessageCacheCanReconcileWithStoredRows() = kotlinx.coroutines.runBlocking {
        fun live(type: String, seq: Int, id: String) = OrbLiveEventReducer.streamFrameToStoredRow(
            "m", type, mapOf("sequence" to seq, "id" to id, "content" to "saved")
        )!!
        val user = live("user_message", 91, "user")
        for (id in listOf(" event ", "seq-93")) {
            val assistant = live("assistant_message", 93, id)
            val events = listOf(user, assistant)
            val history = OrbConversationHistory.merge(emptyList(), events)
            val wire = saved + ("event_id" to id.takeUnless { it == "seq-93" })
            val incoming = listOf(
                saved + mapOf("sequence" to 91, "id" to 10, "event_id" to "user", "event_type" to "user_message"), wire
            )
            val page = delivery(0, 94, incoming)
            assertEquals(true, OrbAnswerRecovery.anchor(
                "account", "m", page, null, null, events, history, { true }
            ) { error("no reanchor") } != null)
            val result = OrbAnswerRecovery.recover(
                "account", "m", page, null, null, events, history, { true }
            ) { _, _ -> error("already covered") }!!
            assertEquals(Action.COMPLETE, result.observation.action)
            assertEquals(12, result.observation.body?.raw?.get("id"))
            val retained = OrbLiveEventReducer.mergeMissionEvents(events, result.rows)
            assertEquals(true, OrbAnswerRecovery.checkpoint("account", "m", events, retained, result) != null)
        }
    }

    @Test
    fun historyProjectionRequiresMatchingRoleContentAndKnownIdentity() = kotlinx.coroutines.runBlocking {
        suspend fun accepts(old: OrbDict, type: String, history: Boolean = true): Boolean {
            val base = listOf(OrbRow(old))
            return OrbAnswerRecovery.anchor(
                "account", "m", delivery(0, 94, listOf(saved + ("event_type" to type))), null, null,
                if (history) emptyList() else base, if (history) base else emptyList(), { true }
            ) { error("no reanchor") } != null
        }
        val projection = mapOf("mission_id" to "m", "sequence" to 93, "content" to "saved")
        for (type in OrbConversationHistory.eventTypes) {
            val user = type == "user_message"
            val old = projection + ("role" to if (user) "user" else "assistant")
            assertEquals(true, accepts(old, type))
            assertEquals(false, accepts(old, type, history = false))
            assertEquals(false, accepts(projection, type))
            assertEquals(false, accepts(old + ("role" to if (user) "assistant" else "user"), type))
            assertEquals(false, accepts(old + ("content" to "different"), type))
            assertEquals(false, accepts(old + ("id" to 13), type))
            assertEquals(false, accepts(old + ("event_type" to "thinking"), type))
            if (!user) {
                assertEquals(false, accepts(old + ("canonical" to (type == "assistant_message")), type))
                assertEquals(false, accepts(old + ("revision" to 4), type))
                assertEquals(false, accepts(old + ("bubble_id" to "other"), type))
            }
        }
    }

    @Test
    fun projectedCanonicalFieldsAreComparedWithTheStoredMetadata() = kotlinx.coroutines.runBlocking {
        val canonical = saved + mapOf(
            "event_type" to "assistant_message_canonical", "sequence" to 91, "id" to 8,
            "metadata" to mapOf("revision" to 3, "bubble_id" to "b")
        )
        val old = OrbConversationHistory.merge(emptyList(), listOf(OrbRow(canonical))).single().raw -
            setOf("event_type", "metadata", "id")
        suspend fun accepts(projection: OrbDict) = OrbAnswerRecovery.anchor(
            "account", "m", delivery(0, 94, listOf(canonical, saved)), null, null,
            emptyList(), listOf(OrbRow(projection)), { true }
        ) { error("no reanchor") } != null
        assertEquals(true, accepts(old))
        assertEquals(false, accepts(old + ("revision" to 2)))
        assertEquals(false, accepts(old + ("bubble_id" to "c")))
    }

    @Test
    fun warmReopenChecksLiveNumbersAgainstTheActualCheckpointWireValues() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "warm-live-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val account = OrbDisk.currentScope()
        val key = "mission_events_m"
        try {
            val live = OrbLiveEventReducer.streamFrameToStoredRow("m", "assistant_message",
                mapOf("sequence" to 91, "content" to "earlier", "revision" to 3L))!!
            OrbReadCache.saveRowsMemoryOnly(key, listOf(live))
            val old = OrbReadCache.answerBase("m")
            val result = OrbAnswerRecovery.recover(
                account, "m", delivery(0, 94, listOf(saved)), null, null, old, emptyList(), { true }
            ) { _, _ -> error("already covered") }!!
            val rows = OrbLiveEventReducer.mergeMissionEvents(old, result.rows)
            assertEquals(true, OrbReadCache.commitAnswer(account, "m", old, rows, result) { true })
            val warm = OrbReadCache.loadRowsAsync(key)
            val disk = OrbDisk.read(key)
            assertEquals(91L, warm.first().raw["sequence"])
            assertEquals(91, OrbJSON.dictList(disk).first()["sequence"])
            val prior = OrbAnswerRecovery.restore(account, "m", warm, disk)
            assertEquals(Action.RETRY, prior?.action)
            assertEquals(94L, OrbAnswerRecovery.requestCursor(account, "m", prior, 91, false))
            for (edit in listOf("sequence" to "91", "sequence" to 92L, "content" to "changed", "partial" to true)) {
                val changed = listOf(OrbRow(live.raw + edit)) + warm.drop(1)
                assertNull(OrbAnswerRecovery.restore(account, "m", changed, disk))
            }
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    @Test
    fun coldLiveCacheKeepsDistinctDisplayKeysWithoutFabricatingStoredIds() = kotlinx.coroutines.runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "live-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        val key = "mission_events_m"
        try {
            val frames = listOf(91, 93).map { seq ->
                OrbLiveEventReducer.streamFrameToStoredRow("m", "assistant_message",
                    mapOf("event_id" to "opaque-$seq", "sequence" to seq, "content" to " saved "))!!
            }
            OrbDisk.write(key, frames.map { it.raw })
            val old = OrbReadCache.answerBase("m")
            assertEquals(2, old.map { it.id }.distinct().size)
            assertEquals(listOf("opaque-91", "opaque-93"), old.map { it.raw["event_id"] })
            assertEquals(true, old.all { it.raw["id"] == null })
            val page = delivery(0, 94, listOf(saved + mapOf("event_id" to "opaque-93", "content" to " saved ")))
            val result = OrbAnswerRecovery.recover(
                OrbDisk.currentScope(), "m", page, null, null, old, OrbConversationHistory.merge(emptyList(), old), { true }
            ) { _, _ -> error("already covered") }!!
            assertEquals(Action.COMPLETE, result.observation.action)
            val rows = OrbLiveEventReducer.mergeMissionEvents(old, result.rows)
            assertEquals(true, OrbReadCache.commitAnswer(OrbDisk.currentScope(), "m", old, rows, result) { true })
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    private fun inbox(kind: String, fields: OrbDict = emptyMap()): OrbRow? {
        val frame = OrbJSON.dict(OrbJSON.parse(
            """{"type":"inbox_answer_push","event_type":"$kind","mission_id":"m","sequence":91,
            "timestamp":"2026-12-13T00:00:00Z","at":"2026-12-13T00:00:00Z","inbox_push":true,
            "id":"seq-91","content":" saved ","success":true,"metadata":{"bubble_id":" b ","revision":3}}"""
        ))!! + fields
        return OrbLiveEventReducer.streamFrameToStoredRow("m", frame["type"] as String, frame)
    }

    @Test
    fun pushedCanonicalAndOrdinaryMessagesSurviveColdRecoveryAndReopen() = kotlinx.coroutines.runBlocking {
        assertNull(inbox("user_message"))
        assertNull(inbox("assistant_message", mapOf("event_type" to null)))
        for (kind in listOf("assistant_message_canonical", "assistant_message")) {
            OrbDisk.setAccountScope("https://test.invalid", "push-${System.nanoTime()}")
            OrbReadCache.clearMemory()
            try {
                val account = OrbDisk.currentScope()
                val key = "mission_events_m"
                val pushed = inbox(kind)!!
                assertEquals(kind, pushed.raw["event_type"])
                assertNull(pushed.raw["event_id"])
                val history = OrbLiveEventReducer.inboxMessages(emptyList(), pushed, contiguous = true)
                val preview = OrbLiveEventReducer.inboxMessages(emptyList(), pushed, contiguous = false).single()
                assertNull(preview.raw["sequence"])
                assertEquals(true, preview.raw["inbox_preview"])
                assertEquals(kind == "assistant_message_canonical", preview.raw["canonical"])
                assertEquals(kind == "assistant_message_canonical", history.single().raw["canonical"])
                assertEquals(" b ", history.single().raw["bubble_id"])
                assertEquals(3, history.single().raw["revision"])
                OrbDisk.write(key, listOf(pushed.raw))
                OrbDisk.write("mission_msgs_m", history.map { it.raw })
                val events = OrbReadCache.answerBase("m")
                val messages = OrbReadCache.loadRows("mission_msgs_m")
                val persisted = saved + mapOf(
                    "id" to 11, "sequence" to 91, "event_type" to kind, "content" to " saved ",
                    "metadata" to mapOf("success" to true, "bubble_id" to " b ", "revision" to 3)
                )
                val anchor = OrbAnswerRecovery.anchor(
                    account, "m", delivery(91, 94, listOf(saved)), 91, null, events, messages, { true }
                ) { delivery(0, 94, listOf(persisted, saved)) }!!
                assertNull(anchor.since)
                val result = OrbAnswerRecovery.recover(
                    account, "m", anchor.page, anchor.since, null, events, messages, { true }
                ) { _, _ -> error("already covered") }!!
                assertEquals(Action.COMPLETE, result.observation.action)
                val initial = OrbJSON.dictList(anchor.page["events"]).map { OrbRow(it) }
                val received = OrbLiveEventReducer.mergeMissionEvents(events, initial)
                val rows = OrbLiveEventReducer.mergeMissionEvents(received, result.rows)
                assertEquals(true, OrbReadCache.commitAnswer(account, "m", events, rows, result) { true })
                OrbReadCache.clearMemory()
                val reopened = OrbReadCache.answerBase("m")
                assertEquals(11, reopened.first().raw["id"])
                assertEquals(kind, reopened.first().raw["event_type"])
                val prior = OrbAnswerRecovery.restore(account, "m", reopened, OrbDisk.read(key))!!
                assertEquals(Action.RETRY, prior.action)
                val replay = OrbAnswerRecovery.recover(
                    account, "m", delivery(94, 94, emptyList()), 94, prior, reopened, messages, { true }
                ) { after, limit ->
                    assertEquals(92L, after)
                    assertEquals(1, limit)
                    delivery(92, 93, listOf(saved))
                }!!
                assertEquals(Action.COMPLETE, replay.observation.action)
            } finally {
                OrbReadCache.clearMemory()
                OrbDisk.clearCurrentScope()
            }
        }
    }

    @Test
    fun liveMessageMarkersSurviveBothWireLocationsAndRejectMalformedCopies() = kotlinx.coroutines.runBlocking {
        suspend fun accepts(fields: OrbDict): Boolean {
            val old = OrbLiveEventReducer.streamFrameToStoredRow("m", "assistant_message",
                mapOf("sequence" to 93, "content" to "Checking") + fields)!!
            return OrbAnswerRecovery.anchor(
                "account", "m", delivery(0, 94, listOf(saved)), null, null,
                listOf(old), OrbConversationHistory.merge(emptyList(), listOf(old)), { true }
            ) { error("no reanchor") } != null
        }
        for (key in listOf("partial", "truncated", "inbox_preview")) {
            fun markers(top: Any, nested: Any) = mapOf(key to top, "metadata" to mapOf(key to nested))
            assertEquals(true, accepts(markers(true, false)))
            assertEquals(true, accepts(markers(false, true)))
            assertEquals(false, accepts(markers(false, false)))
            assertEquals(false, accepts(markers(true, "false")))
            assertEquals(false, accepts(markers(1, true)))
        }
        val interrupted = mapOf("completion_evidence" to mapOf("classification_source" to "partial_turn_interrupted"))
        assertEquals(true, accepts(mapOf("metadata" to interrupted)))
        assertEquals(true, accepts(interrupted))
        assertEquals(false, accepts(interrupted + ("metadata" to mapOf("completion_evidence" to false))))
        assertEquals(false, accepts(mapOf("partial" to true, "completion_evidence" to mapOf("classification_source" to 3))))
        for ((key, value) in mapOf("bubble_id" to " b ", "revision" to 3, "success" to true)) {
            assertEquals(false, accepts(mapOf("partial" to true, key to value, "metadata" to mapOf(key to "other"))))
        }
    }

    @Test
    fun syntheticSequenceIdentifiersAreOnlyFallbacks() {
        val kind = "assistant_message_canonical"
        assertNull(inbox(kind, mapOf("id_synthetic" to true))!!.raw["event_id"])
        assertEquals("seq-91", inbox(kind, mapOf("id_synthetic" to false))!!.raw["event_id"])
        assertEquals("seq-91", inbox(kind, mapOf("id" to null, "event_id" to "seq-91"))!!.raw["event_id"])
        val flat = inbox(kind, mapOf("metadata" to emptyMap<String, Any>(), "bubble_id" to " b ", "revision" to 3))!!
        assertEquals(" b ", flat.dict("metadata")!!["bubble_id"])
        assertEquals(3, flat.dict("metadata")!!["revision"])
        assertEquals(emptyList<OrbRow>(), OrbLiveEventReducer.inboxMessages(
            emptyList(), inbox(kind, mapOf("metadata" to mapOf("success" to false)))!!, contiguous = false
        ))
    }

    @Test
    fun coreSyncFramesMatchStoredMessageProjections() {
        val cases = OrbJSON.dictList(OrbSpec.dict("fixtures/sync-wire-events.json")["cases"])
        assertEquals(true, cases.map { it["name"] }.containsAll(listOf(
            "explicit-sequence-id", "generated-sequence-id", "event-id-only", "inbox", "non-object",
            "top-level-preview", "conflicting-copies", "nested-preview"
        )))
        for (case in cases) {
            val frame = OrbJSON.dict(case["frame"])!!
            val stored = OrbJSON.dict(case["stored"])!!
            val live = OrbLiveEventReducer.streamFrameToStoredRow(
                frame["mission_id"] as String, frame["type"] as String, frame
            )!!
            assertNull(live.raw["id"])
            val cached = OrbJSON.dict(OrbJSON.parse(OrbJSON.stringify(live.raw)))!!
            for (key in listOf(
                "mission_id", "sequence", "event_type", "timestamp", "event_id", "content", "metadata",
                "partial", "truncated", "inbox_preview", "completion_evidence", "bubble_id", "revision", "success"
            )) {
                assertEquals("${case["name"]} $key", stored[key], cached[key])
            }
        }
    }
}
