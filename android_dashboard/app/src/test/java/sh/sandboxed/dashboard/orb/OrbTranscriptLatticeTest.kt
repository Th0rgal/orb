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

    private fun thought(seq: Long, text: String, vararg meta: Pair<String, Any?>) =
        event(seq, text, "thinking").let { it.copy(raw = it.raw + ("metadata" to mapOf(*meta))) }

    private fun thoughts(rows: List<OrbRow>, pieces: Boolean = false) =
        OrbTimelineBuilder.buildBase(emptyList(), rows, false, true, null, thoughtPieces = pieces).turns
            .filterIsInstance<OrbTurn.WorkFold>().flatMap { it.steps }.map { it.detail }

    @Test fun oneThoughtIsOneStep() {
        val rows = listOf(thought(2, "Read", "thought_id" to "t1"), thought(5, "Read the log", "thought_id" to "t1"))
        assertEquals(listOf("Read the log"), thoughts(rows))
        assertEquals(listOf(5L), OrbTranscriptLattice.merge(rows.take(1), rows.drop(1)).map { it.sequenceLong() })
        assertEquals(listOf("Read the log"), thoughts(rows.drop(1) + thought(6, "Read", "thought_id" to "t1", "truncated" to true)))
        // The page's shortened copy goes through the same merge as the screen's rows.
        val page = listOf(event(1, "go", "user_message"), thought(6, "Read", "thought_id" to "t1", "truncated" to true))
        val merged = OrbTranscriptLattice.merge(listOf(event(1, "go", "user_message")) + thought(5, "Read the log", "thought_id" to "t1"), page)
        assertEquals(listOf("Read the log"), thoughts(merged))
        // Two thoughts with the same text are still two.
        assertEquals(2, thoughts(rows + thought(7, "Read the log", "thought_id" to "t2")).size)
    }

    @Test fun storedPiecesJoinAndWholeThoughtsStayApart() {
        val pieces = listOf("Read ", "the ", "log").mapIndexed { i, text -> thought(2L + i, text, "fragment" to true) }
        val merged = thought(4, "the log", "fragment" to true, "from_sequence" to 3)
        assertEquals(listOf("Read the log"), thoughts(pieces))
        assertEquals(listOf("Read the log"), thoughts(pieces.take(2) + merged))
        val shortened = thought(4, "t", "fragment" to true, "from_sequence" to 2, "truncated" to true)
        assertEquals(listOf("Read the"), thoughts(pieces.take(2) + shortened).map { it?.trim() })
        val unmarked = listOf(thought(2, "First plan"), thought(3, "Second plan"))
        assertEquals(listOf("First plan", "Second plan"), thoughts(unmarked))
        assertEquals(listOf("First planSecond plan"), thoughts(unmarked, pieces = true))
    }

    @Test fun aRewrittenThoughtLeavesNoHoleInTheCoverage() {
        val live = OrbTranscriptLattice.merge(
            listOf(event(1, "go", "user_message"), thought(2, "Read", "thought_id" to "t1")),
            listOf(thought(3, "Read the log", "thought_id" to "t1"), event(4, "{}", "tool_call")))
        assertEquals(listOf(1L, 3L, 4L), live.map { it.sequenceLong() })
        assertTrue(OrbTranscriptLattice.coversThrough(live, 4))
        val joined = listOf(event(1, "go", "user_message"), thought(31, "log", "fragment" to true, "from_sequence" to 2))
        assertTrue(OrbTranscriptLattice.coversThrough(joined, 31))
        // The server's page skips the sequences a growing row left behind.
        val bundle = mapOf<String, Any?>("page_max_seq" to 9, "events" to listOf(event(7, "{}", "tool_call").raw, event(9, "ok", "tool_result").raw))
        assertEquals(9L, OrbTranscriptLattice().open(bundle, since = 4).appliedThrough(4))
    }

    @Test fun aGrowingThoughtIsStoredLive() {
        val row = OrbLiveEventReducer.streamFrameToStoredRow("m", "thinking",
            mapOf("sequence" to 3, "content" to "Read", "thought_id" to "t1", "done" to false))!!
        assertEquals("t1", OrbTranscriptLattice.thoughtField(row, "thought_id"))
        assertEquals(false, OrbTranscriptLattice.thoughtField(row, "done"))
    }

    @Test fun anEmptyRunningTurnLoadsThenOffersRetry() {
        fun load(read: Boolean = false, failed: Boolean = false, stalled: Boolean = false, empty: Boolean = true, live: Boolean = true) =
            OrbActivityLoad.of(live, empty, read, failed, stalled)
        assertEquals(OrbActivityLoad.Loading, load())
        assertEquals(OrbActivityLoad.Retry, load(stalled = true))
        assertEquals(OrbActivityLoad.Retry, load(read = true, failed = true))
        assertNull(load(read = true))
        assertNull(load(failed = true, empty = false))
        assertNull(load(live = false))
    }

    /** The same trace Lean (`TurnOutcomeTests`) and desktop (`transcript-lattice-fixture.test.ts`) replay. */
    @Test fun replaysTheSharedLatticeTrace() {
        val fixture = OrbSpec.dict("fixtures/transcript-lattice.json")
        val frames = OrbJSON.dictList(fixture["frames"])
        val expected = (fixture["expectedUsed"] as List<*>).map { (it as Number).toInt() }
        assertEquals(frames.size, expected.size)
        fun rank(lattice: OrbTranscriptLattice): Int {
            val row = lattice.events().singleOrNull() ?: return 0
            return if (row.raw["_spine"] == true) 1 else if (row.raw["truncated"] == true) 2 else 3
        }
        var lattice = OrbTranscriptLattice()
        var epoch = 0L
        var resets = 0
        frames.forEachIndexed { index, frame ->
            val usage = (frame["context"] as List<*>).map { (it as Number).toLong() }
            if (epoch != 0L && usage[0] > epoch) {
                assertEquals((fixture["expectedDetailBeforeReset"] as Number).toInt(), rank(lattice))
                val context = lattice.context
                lattice = OrbTranscriptLattice().apply { observeContext(context) }
                resets++
            }
            if (usage[0] >= epoch) {
                epoch = usage[0]
                val before = rank(lattice)
                val row = event(1, "tool", "tool_result")
                when ((frame["detail"] as Number).toInt()) {
                    1 -> lattice.join(listOf(row.copy(raw = row.raw + ("_spine" to true))))
                    2 -> lattice.join(listOf(row.copy(raw = row.raw + ("truncated" to true))))
                    3 -> lattice.join(listOf(row))
                }
                assertTrue(rank(lattice) >= before)
            }
            lattice.observeContext(mapOf("epoch" to usage[0], "revision" to usage[1],
                "used_tokens" to usage[2], "limit_tokens" to usage[3]))
            assertEquals(expected[index], (lattice.context?.get("used_tokens") as Number).toInt())
        }
        assertEquals(1, resets)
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
