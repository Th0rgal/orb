package sh.sandboxed.dashboard.orb

import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.click
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performTouchInput
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp")
class OrbTableInteractionTest {
    @get:Rule val rule = createComposeRule()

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
        fun tap() = rule.onNodeWithText("View report").performTouchInput { click() }
        tap()
        rule.runOnIdle { mission.value = "second" }
        tap()
        rule.onNodeWithText("Read notes").performTouchInput { click() }
        rule.onNodeWithText("Blocked").performTouchInput { click() }
        rule.runOnIdle { assertEquals(listOf("first/result.md", "second/result.md", "second/notes.md"), opened) }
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
