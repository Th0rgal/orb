package sh.sandboxed.dashboard.orb

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.referentialEqualityPolicy
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTextExactly
import androidx.compose.ui.test.isDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A passive plain-text layout check in a synthetic foreground pane. No production collector. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp")
class OrbAnswerVisibilityTest {
    @get:Rule val rule = createComposeRule()

    private val open = Any()
    private val text = "Checked answer"
    private val body = OrbRow(mapOf(
        "id" to 12, "sequence" to 1, "mission_id" to "m", "event_type" to "assistant_message",
        "content" to text, "metadata" to mapOf("answer_generation" to "5", "answer_job" to "j")
    ))
    private val events = listOf(body)
    private val rendered = SemanticsPropertyKey<OrbTurn.Assistant>("RenderedAssistant")

    @Test
    fun onlyCurrentUnreplacedProjectedAnswerIsDisplayed() {
        val page = mapOf(
            "protocol" to 1, "mission" to mapOf("id" to "m", "run_generation" to 5), "page_max_seq" to 2,
            "recovery" to mapOf(
                "version" to 1, "mission" to "m", "job" to "j", "projection" to "events",
                "epoch" to "1", "generation" to "5", "after" to "0", "through" to "2",
                "terminal" to "2", "message" to "1", "outcome" to "text"
            )
        )
        val observation = OrbAnswerRecovery.observe("account", "m", page, events.asSequence(), null, null)!!
        val checked = checkNotNull(observation.checkedRow)
        fun project(rows: List<OrbRow>): OrbTurn.Assistant? {
            var item: OrbTurn.Assistant? = null
            val base = OrbTimelineBuilder.buildBase(emptyList(), rows, false, false, null) { source, turn ->
                if (source === checked) item = turn
            }
            return item?.takeIf { turn ->
                base.turns.singleOrNull { it.id == turn.id } === turn &&
                    !turn.isStreaming && turn.text == checked.raw["content"]
            }
        }
        val turn = checkNotNull(project(events))
        val copy = OrbRow(body.raw.toMap())
        val preview = OrbRow(body.raw + ("partial" to true))
        assertNull(project(listOf(copy)))
        assertNull(project(listOf(preview)))
        // Duplicate text from a later event replaces the checked row during deduplication.
        assertNull(project(events + OrbRow(body.raw + mapOf("sequence" to 2, "id" to 13))))

        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val shown = mutableStateOf(listOf(turn), referentialEqualityPolicy())
        rule.setContent {
            LazyColumn(Modifier.height(160.dp).testTag("pane")) {
                items(shown.value, key = { it.id }) { item ->
                    OrbAssistantTurnView(item, core, "m", null, {}, Modifier.semantics { this[rendered] = item })
                }
                item { Box(Modifier.height(500.dp)) }
            }
        }
        fun visible(
            navigation: Any = open, active: Boolean = true,
            current: OrbAnswerRecovery.Observation = observation, rows: List<OrbRow> = events,
            turns: List<OrbTurn> = shown.value,
        ): Boolean {
            if (!active || navigation !== open || current !== observation || current.checkedRow !== checked ||
                rows.singleOrNull { it.int("sequence") == checked.int("sequence") } !== checked ||
                turns.singleOrNull { it.id == turn.id } !== turn) return false
            val exact = SemanticsMatcher("exact projected assistant") { it.config.getOrNull(rendered) === turn }
            return rule.onNode(hasTextExactly(text) and hasAnyAncestor(exact), useUnmergedTree = true).isDisplayed()
        }
        assertTrue(visible())
        assertFalse(visible(active = false))
        assertFalse(visible(navigation = Any()))
        assertFalse(visible(current = observation.copy()))
        assertFalse(visible(rows = listOf(copy)))
        assertFalse(visible(rows = listOf(preview)))
        assertFalse(visible(rows = events + copy))
        assertFalse(visible(turns = emptyList()))
        rule.onNodeWithTag("pane").performScrollToIndex(1)
        assertFalse(visible())
        rule.onNodeWithTag("pane").performScrollToIndex(0)
        assertTrue(visible())
        rule.runOnIdle { shown.value = listOf(turn.copy()) }
        // Even a stale model snapshot cannot certify a recycled Compose node.
        assertFalse(visible(turns = listOf(turn)))
    }
}
