package sh.sandboxed.dashboard.orb

import org.junit.Assert.*
import org.junit.Test

class OrbTranscriptLatticeTest {
    private fun event(seq: Long, text: String, kind: String = "assistant_message") = OrbRow(mapOf(
        "sequence" to seq, "event_type" to kind, "mission_id" to "mission", "content" to text
    ))

    @Test fun replayRequiresNonemptyContiguousRawCoverage() {
        val first = event(40, "first")
        val middle = event(41, "middle")
        val last = event(42, "last")
        assertFalse(OrbTranscriptLattice.coversThrough(emptyList(), 0))
        assertFalse(OrbTranscriptLattice.coversThrough(listOf(first, last), 42))
        assertFalse(OrbTranscriptLattice.coversThrough(listOf(first, middle.copy(raw = middle.raw + ("_spine" to true)), last), 42))
        assertTrue(OrbTranscriptLattice.coversThrough(listOf(first, middle, last), 42))
        assertFalse(OrbTranscriptLattice.coversThrough(listOf(first, middle, last), 43))
    }

    @Test fun nestedTruncationCannotWinAndPresentationSurvivesEnrichment() {
        val tool = event(17, "full", "tool_result")
        val partial = tool.copy(raw = tool.raw + mapOf("id" to 123, "content" to "longer summary",
            "metadata" to mapOf("truncated" to true, "presentation" to "work")))
        val full = tool.copy(raw = tool.raw + ("metadata" to mapOf("presentation" to "answer", "other" to 7)))
        val result = OrbTranscriptLattice.merge(listOf(partial), listOf(full, partial)).single()
        assertEquals("full", result.str("content"))
        assertEquals(mapOf("presentation" to "work", "other" to 7), result.dict("metadata"))
    }

    @Test fun shuffledPagesConvergeWithoutDroppingFinalTurnsOrToolDetail() {
        val turns = (1L..50L).flatMap { turn ->
            val base = turn * 14
            listOf(event(base, "question $turn", "user_message"), event(base + 13, "reply $turn")) +
                (1..12).map { event(base + it, "tool $it", "tool_call") }
        }
        val pages = turns.chunked(140) + listOf(turns.map { it.copy(raw = it.raw + ("_spine" to true)) },
            turns.filter { it.str("event_type") == "tool_call" }.map { it.copy(raw = it.raw + mapOf("truncated" to true, "content" to "short")) })
        val expected = OrbTranscriptLattice().join(turns).events()
        repeat(10) { seed ->
            val lattice = OrbTranscriptLattice()
            var count = 0
            for (page in pages.shuffled(kotlin.random.Random(seed))) {
                lattice.join(page)
                val next = lattice.events().count { it.str("event_type") == "assistant_message" }
                assertTrue(next >= count)
                count = next
            }
            assertEquals(expected, lattice.join(turns).events())
        }
    }

    @Test fun gapsBridgeReplayButDoNotClaimRawDetail() {
        val state = OrbTranscriptLattice().join(listOf(event(1, "one"))).open(mapOf(
            "events" to listOf(event(10, "ten").raw), "gap_spine" to listOf(event(4, "four").raw),
            "gap" to mapOf("from_seq" to 2, "to_seq" to 9)
        ))
        assertEquals(1L, state.rawIntervals.through(1))
        assertEquals(10L, state.covered.through(1))
        assertEquals(setOf(4L), state.spineSeqs)
        state.rawIntervals.add(2, 9)
        assertEquals(mapOf(1L to 10L), state.rawIntervals.ranges())
        assertNull(OrbTranscriptLattice().open(mapOf("unchanged" to true, "max_seq" to 100)).covered.through(1))
    }

    @Test fun versionedContextAndSingleEventPresentation() {
        val lattice = OrbTranscriptLattice()
        for (rev in listOf(4, 8, 2)) lattice.observeContext(mapOf("epoch" to 1, "revision" to rev))
        assertEquals(8, lattice.context?.get("revision"))
        lattice.observeContext(mapOf("epoch" to 2, "revision" to 1))
        assertEquals(1, lattice.context?.get("revision"))
        val row = event(42, "[CONTROLLER_WAKE] literal", "user_message")
        val user = row.copy(raw = row.raw + ("metadata" to mapOf("presentation" to "user")))
        val turn = OrbTimelineBuilder.build(emptyList(), listOf(user), "", false, null).single()
        assertTrue(turn is OrbTurn.User)
        assertTrue(turn.id.contains("seq:42"))
    }

    @Test fun lateDeltasCannotReopenAFinalizedAnswer() {
        val turn = OrbTurnText()
        turn.reconcileStored(OrbTurnText.rows(listOf(event(1, "done"))), working = true)
        turn.applyTextDelta(mapOf("delta" to "late"))
        assertEquals("", turn.renderedText)
    }

    @Test fun reverseBlocksKeepSequenceKeysAndVariantTypes() {
        val turn = OrbTurn.Assistant("assistant:seq:200", "first\n\n```kt\nval text = 1\n```\n\nlast", null)
        val rows = transcriptItems(turn).filterNot { it.footer }
        assertEquals(listOf(2, 1, 0), rows.map { it.index })
        assertEquals(OrbMdBlock.CodeBlock::class.java, rows[1].contentType)
        assertEquals("assistant:seq:200:0", rows.last().key)
    }

    @Test fun tailIsBoundedByUtf8BytesNotCharacters() {
        val messages = (1..30).map { OrbRow(mapOf("sequence" to it, "content" to "界".repeat(800), "role" to "assistant")) }
        val tail = OrbTranscriptLattice.tail(messages)
        assertEquals(30, tail.last()["sequence"])
        assertTrue(OrbJSON.stringify(tail).toByteArray().size < 15000)
    }

    @Test fun oversizedReplyLeavesAReplaceableBottomPreview() {
        val row = event(300, "界".repeat(20000) + "last line")
        val preview = OrbRow(OrbTranscriptLattice.tail(listOf(row)).single())
        assertTrue(preview.str("content")!!.endsWith("last line"))
        assertEquals(row, OrbTranscriptLattice.merge(listOf(preview), listOf(row)).single())
    }

    @Test fun queuedDeltasFlushOnceAndResetDropsPreviousTurn() {
        val live = OrbLiveText(kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob()),
            frameMs = 60000, frameDispatcher = kotlinx.coroutines.Dispatchers.Unconfined)
        repeat(30) { live.enqueueTextDelta(mapOf("delta" to "x")) }
        assertEquals("", live.text)
        live.flush()
        assertEquals("x".repeat(30), live.text)
        assertEquals(1, live.renders)
        live.enqueueTextDelta(mapOf("delta" to "old"))
        live.resetTurn()
        live.flush()
        assertEquals("", live.text)
    }
}
