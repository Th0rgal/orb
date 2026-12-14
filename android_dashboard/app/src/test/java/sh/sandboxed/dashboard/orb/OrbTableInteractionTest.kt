package sh.sandboxed.dashboard.orb

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp")
class OrbTableInteractionTest {
    @get:Rule val rule = createComposeRule()

    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Test fun sameTableAfterMissionChangeUsesCurrentOwnerAtTapTime() {
        val mission = mutableStateOf("first")
        val opened = mutableListOf<String>()
        rule.setContent {
            val owner = mission.value
            val files = OrbFileContext(OrbFileScope(owner, null)) { opened.add("$owner/${it.path}") }
            CompositionLocalProvider(LocalOrbFiles provides files) {
                OrbRichText("| Item | Other |\n| --- | --- |\n| [View report](result.md) | [Read notes](notes.md) |\n| [Blocked](javascript:bad) | Text |")
            }
        }
        // A cell has a minimum width. Its center need not overlap the text.
        // Query layout only, then dispatch a real touch on a rendered glyph.
        fun tap(label: String, vararg expected: String) {
            val node = rule.onNodeWithText(label, useUnmergedTree = true)
            val layouts = mutableListOf<TextLayoutResult>()
            node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { getLayout ->
                check(getLayout(layouts)) { "No text layout for $label" }
            }
            val layout = layouts.single()
            assertEquals(label, layout.layoutInput.text.text)
            val glyph = layout.getBoundingBox(label.length / 2)
            check(glyph.width > 0f && glyph.height > 0f) { "Empty glyph for $label at $glyph" }
            node.performTouchInput { click(glyph.center) }
            rule.runOnIdle { assertEquals("After tapping $label at $glyph", expected.toList(), opened) }
        }
        tap("View report", "first/result.md")
        rule.runOnIdle { mission.value = "second" }
        tap("View report", "first/result.md", "second/result.md")
        tap("Read notes", "first/result.md", "second/result.md", "second/notes.md")
        tap("Blocked", "first/result.md", "second/result.md", "second/notes.md")
    }

    @Test fun streamAndResizeFollowTheTailWithoutScrollEventsUntilTheReaderMoves() {
        val scroll = ScrollState(0)
        val height = mutableStateOf(200)
        val viewport = mutableStateOf(100)
        val request = mutableStateOf<Long?>(null)
        rule.setContent {
            FollowSideTail(scroll, "parent", request.value)
            Box(Modifier.width(200.dp).height(viewport.value.dp).verticalScroll(scroll)) {
                Box(Modifier.height(height.value.dp).width(160.dp))
            }
        }
        rule.runOnIdle {
            assertEquals(scroll.maxValue, scroll.value)
            height.value += 100
        }
        rule.runOnIdle {
            assertEquals(scroll.maxValue, scroll.value)
            viewport.value -= 40
        }
        rule.runOnIdle {
            assertEquals(scroll.maxValue, scroll.value)
            scroll.dispatchRawDelta(-30f)
        }
        val readingAt = rule.runOnIdle { scroll.value }
        rule.runOnIdle { height.value += 100 }
        rule.runOnIdle {
            assertEquals(readingAt, scroll.value)
            request.value = 42L
        }
        rule.runOnIdle { assertEquals(scroll.maxValue, scroll.value) }
    }
}
