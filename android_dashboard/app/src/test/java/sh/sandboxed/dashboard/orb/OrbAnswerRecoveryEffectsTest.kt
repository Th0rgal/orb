package sh.sandboxed.dashboard.orb

import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.BasicFileAttributes
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertSame
import org.junit.Test
import sh.sandboxed.dashboard.orb.OrbAnswerRecovery.Action
import sh.sandboxed.dashboard.orb.OrbAnswerRecovery.Observation

class OrbAnswerRecoveryEffectsTest {
    private val trace = OrbSpec.dict("fixtures/answer-recovery-effects.json")
    private val steps = OrbJSON.dictList(trace["steps"])
    private fun OrbDict.word(key: String) = (get(key) as Number).toLong()
    private val message = trace.word("message")

    private fun rows(step: OrbDict): List<OrbDict> {
        val row = OrbJSON.dict(step["row"]) ?: return emptyList()
        return listOf(row + mapOf(
            "id" to 2, "mission_id" to "m", "sequence" to message.toInt(),
            "event_type" to "assistant_message",
            "metadata" to mapOf("answer_generation" to "5", "answer_job" to "j")
        ))
    }

    private fun page(step: OrbDict, lookup: Boolean = false): OrbDict {
        val end = if (lookup) message else step.word("through")
        val start = if (lookup) message - 1 else step.word("after")
        return mapOf(
            "protocol" to 1, "mission" to mapOf("id" to "m", "run_generation" to 5),
            "events" to rows(step), "page_max_seq" to end.toInt(),
            "recovery" to mapOf(
                "version" to 1, "mission" to "m", "job" to "j", "projection" to "events",
                "epoch" to "9007199254740993", "generation" to "5", "outcome" to "text",
                "after" to start.toString(), "through" to end.toString(),
                "message" to message.toString(), "terminal" to trace.word("terminal").toString()
            )
        )
    }

    @Test
    fun revisionAndShadowTrace() {
        var cursor = 0L
        var prior: Observation? = null
        assertEquals(6, steps.size)
        for (step in steps) {
            val row = OrbJSON.dict(step["row"])
            // JNI has independent revision words. The v1 wire adapter uses
            // sequence as revision and treats the old row as a preview.
            val code = OrbKernel.orbRecoverAnswerStep(
                1, 1, 1, 0, cursor, step.word("after"), step.word("through"),
                trace.word("terminal"), message, trace.word("revision"),
                if (row == null) 0L else message, row?.word("revision") ?: 0L
            )
            assertEquals(step["name"].toString(), step.word("code").toInt(), code)
            val events = rows(step).map { OrbRow(it) }
            val obs = OrbAnswerRecovery.observe(
                "account", "m", page(step), events.asSequence(), prior?.through?.toLong(), prior
            )!!
            assertEquals(Action.entries[code and 15], obs.action)
            assertEquals(code and 16 != 0, obs.commit)
            assertEquals(step["visible"], obs.checkedRow?.raw?.get("content"))
            val reason = when {
                obs.action == Action.REFUSED && step.word("after") != cursor -> "discontinuous"
                obs.action == Action.FETCH_BODY && row?.word("revision") != trace.word("revision") -> "wrong-revision"
                else -> null
            }
            assertEquals(step["reason"], reason)
            assertNull(obs.body)
            assertNull(OrbAnswerRecovery.checkpoint("account", "m", emptyList(), events, OrbAnswerRecovery.Delivery(obs)))
            if (obs.commit) cursor = obs.through.toLong()
            if (obs.action != Action.REFUSED) prior = obs
            assertEquals(step.word("cursor"), cursor)
        }
    }

    @Test
    fun boundedReadsAndPublication() = runBlocking {
        OrbDisk.setAccountScope("https://test.invalid", "effects-${System.nanoTime()}")
        OrbReadCache.clearMemory()
        try {
            replay(OrbDisk.currentScope())
        } finally {
            OrbReadCache.clearMemory()
            OrbDisk.clearCurrentScope()
        }
    }

    private suspend fun replay(account: String) {
        val key = "mission_events_m"
        val base = OrbReadCache.answerBase("m")
        val effects = mutableListOf<String>()
        var durable: Long? = null
        fun checkStep(index: Int) {
            val step = steps[index]
            assertEquals(step["name"].toString(), step["effects"], effects)
            assertEquals((step["checkpoint"] as? Number)?.toLong(), durable)
            if (durable == null) assertNull(OrbDisk.read(key))
            effects.clear()
        }
        val result = OrbAnswerRecovery.recover(
            account, "m", page(steps[0]), null, null, emptyList(), emptyList(), { true }
        ) { after, limit ->
            effects.add(if (limit == 1) "body:${after + 1}" else "page:$after")
            when {
                after == 84L -> {
                    checkStep(0)
                    val prior = OrbAnswerRecovery.observe(account, "m", page(steps[0]), emptySequence(), null, null)
                    val gap = OrbAnswerRecovery.recover(
                        account, "m", page(steps[1]), after, prior, emptyList(), emptyList(), { true }
                    ) { _, _ -> error("gap must not fetch") }!!
                    assertEquals(OrbAnswerRecovery.rejected(), gap)
                    checkStep(1)
                    page(steps[2])
                }
                limit == 150 -> { checkStep(2); page(steps[3]) }
                else -> { checkStep(3); page(steps[4], lookup = true) }
            }
        }!!
        assertEquals(Action.COMPLETE, result.observation.action)
        assertEquals(rows(steps[4]), result.rows.map { it.raw })
        // A successful installation atomically replaces this file and publishes
        // a new cache list. Equal decoded bytes alone cannot detect a rewrite.
        val file = File(System.getProperty("java.io.tmpdir"), "Orb/${account}_$key.json").toPath()
        fun fileKey() = requireNotNull(Files.readAttributes(file, BasicFileAttributes::class.java).fileKey())
        assertEquals(true, OrbReadCache.commitAnswer(account, "m", base, result.rows, result) { true })
        val published = OrbReadCache.answerBase("m")
        assertNotSame(base, published)
        published.forEach { effects.add("deliver:${it.int("sequence")}") }
        val installed = fileKey()
        val saved = OrbDisk.read(key)!!
        OrbReadCache.clearMemory()
        val reopened = OrbReadCache.answerBase("m")
        assertNotSame(published.single(), reopened.single())
        assertEquals(rows(steps[4]), reopened.map { it.raw })
        val restored = OrbAnswerRecovery.restore(account, "m", reopened, saved)!!
        assertEquals(Action.RETRY, restored.action)
        assertNull(restored.body)
        assertNull(restored.checkedRow)
        durable = restored.through.toLong()
        effects.add("store:$durable")
        checkStep(4)
        val replay = OrbAnswerRecovery.recover(
            account, "m", page(steps[5]), durable, restored, reopened, emptyList(), { true }
        ) { _, _ -> error("duplicate must not fetch") }!!
        assertEquals(false, replay.observation.commit)
        assertEquals(Action.COMPLETE, replay.observation.action)
        assertEquals(rows(steps[5]), replay.rows.map { it.raw })
        assertSame(reopened, OrbReadCache.answerBase("m"))
        assertEquals(true, OrbReadCache.commitAnswer(account, "m", reopened, replay.rows, replay) { true })
        val current = OrbReadCache.answerBase("m")
        if (current !== reopened) current.forEach { effects.add("deliver:${it.int("sequence")}") }
        if (fileKey() != installed) effects.add("store:$durable")
        assertEquals(saved, OrbDisk.read(key))
        checkStep(5)

        // A stale writer must fail even when proposing the identical payload.
        assertEquals(false, OrbReadCache.commitAnswer(account, "m", base, replay.rows, replay) { true })
        assertEquals(false, OrbReadCache.commitAnswer(account, "m", reopened, replay.rows, replay) { false })
        assertSame(reopened, OrbReadCache.answerBase("m"))
        assertEquals(installed, fileKey())

        // An ordinary save can remove the trailer. The same replay must repair it.
        OrbDisk.write(key, reopened.map { it.raw })
        assertNull(OrbAnswerRecovery.restore(account, "m", reopened, OrbDisk.read(key)))
        assertEquals(true, OrbReadCache.commitAnswer(account, "m", reopened, replay.rows, replay) { true })
        assertEquals(saved, OrbDisk.read(key))
        val repaired = OrbReadCache.answerBase("m")
        assertNotSame(reopened, repaired)

        // A new sequence is a correction even after an identical replay.
        val next = page(steps[5])
        val corrected = rows(steps[5]).single() + mapOf(
            "id" to 3, "sequence" to 95, "revision" to 3, "content" to "corrected"
        )
        val notice = OrbJSON.dict(next["recovery"])!! + mapOf(
            "message" to "95", "terminal" to "96", "through" to "96"
        )
        val correction = OrbAnswerRecovery.recover(
            account, "m", next + mapOf("recovery" to notice, "page_max_seq" to 96, "events" to listOf(corrected)),
            durable, replay.observation, repaired, emptyList(), { true }
        ) { _, _ -> error("the correction already contains its body") }!!
        assertEquals(Action.COMPLETE, correction.observation.action)
        assertEquals(true, correction.observation.commit)
        assertEquals(corrected, correction.observation.body?.raw)
        assertEquals(true, OrbReadCache.commitAnswer(
            account, "m", repaired, repaired + correction.rows, correction
        ) { true })
        assertEquals(listOf(93, 95), OrbReadCache.answerBase("m").map { it.int("sequence") })
        OrbReadCache.clearMemory()
        val latest = OrbReadCache.answerBase("m")
        assertEquals(listOf(repaired.single().raw, corrected), latest.map { it.raw })
        assertEquals(96uL, OrbAnswerRecovery.restore(account, "m", latest, OrbDisk.read(key))!!.through)
    }
}
