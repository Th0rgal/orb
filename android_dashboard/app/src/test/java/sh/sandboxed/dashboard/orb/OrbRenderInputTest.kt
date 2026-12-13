package sh.sandboxed.dashboard.orb

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.unit.Velocity
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class OrbRenderInputTest {
    @Test fun tableLinksKeepTheirOwnTargetsAndBlockedLinksHaveNoAction() {
        val raw = """
            | Repo | PR |
            | --- | --- |
            | [LeanKey](https://github.com/Th0rgal/leankey) | [View PR](https://github.com/Th0rgal/lean-native/pull/231) |
            | [View report](reports/result.md) | [Blocked](javascript:bad) |
        """.trimIndent()
        for (streaming in listOf(false, true)) {
            val table = parseMdBlocks(cleanRichText(raw, streaming)).filterIsInstance<OrbMdBlock.Table>().single()
            val opened = mutableListOf<String>()
            for (cell in table.rows.flatten()) {
                val text = parseInlineAnnotated(cell, streaming) { opened.add(it) }
                for (range in text.getLinkAnnotations(0, text.length)) {
                    assertEquals(0, range.start)
                    assertEquals(text.length, range.end)
                    val link = range.item as LinkAnnotation.Clickable
                    link.linkInteractionListener!!.onClick(link)
                }
            }
            assertEquals(listOf("https://github.com/Th0rgal/leankey", "https://github.com/Th0rgal/lean-native/pull/231", "reports/result.md"), opened)
        }
    }

    @Test fun browserOfOlderSideTurnsDoesNotJumpWhenMeasuredAnswerGrows() {
        assertFalse(followSideTail(Int.MAX_VALUE, Int.MAX_VALUE, 0, false))
        assertTrue(followSideTail(Int.MAX_VALUE, 80, 0, false))
        assertTrue(followSideTail(80, 112, 80, false))
        assertTrue(followSideTail(112, 180, 112, false))
        assertFalse(followSideTail(112, 180, 41, false))
        assertTrue(followSideTail(112, 180, 41, true))
        assertTrue(followSideTail(112, 180, 111, false))
        assertFalse(followSideTail(180, 112, 112, false))
    }

    @Test fun sideTurnsKeepTheirOwnFileOwnerAcrossRotations() {
        val events = listOf(
            OrbRow("e1", mapOf("sequence" to 10L, "event_type" to "user_message", "content" to "Question")),
            OrbRow("e2", mapOf("sequence" to 11L, "event_type" to "assistant_message", "content" to "[View report](result.md)"))
        )
        val old = OrbSideAgent.parseTurns("child-a", events, active = false)
        val live = OrbSideAgent.parseTurns("child-b", events, active = true)
        val completed = OrbSideAgent.parseTurns("child-b", events, active = false)
        assertEquals("child-b", live.open?.missionId)
        assertEquals(setOf("child-a", "child-b"), OrbSideAgent.mergeTurns(listOf(old.turns, completed.turns)).map { it.missionId }.toSet())
    }

    @Test fun textFieldKeepsVerticalOverflowAndLeavesHorizontalNavigationAlone() = runBlocking {
        for (y in listOf(-15.5f, 15.5f)) {
            assertEquals(Offset.Zero, OrbComposerScroll.onPreScroll(Offset(4f, y), NestedScrollSource.UserInput))
            assertEquals(Offset(0f, y), OrbComposerScroll.onPostScroll(Offset(0f, y), Offset(4f, y), NestedScrollSource.UserInput))
            assertEquals(Velocity(0f, y), OrbComposerScroll.onPostFling(Velocity.Zero, Velocity(4f, y)))
        }
    }
}
