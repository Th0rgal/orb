package sh.sandboxed.dashboard.orb

import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.click
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class OrbCodeCopyTest {
    @get:Rule val rule = createComposeRule()

    @Test fun copiesOnlyCodeAndResetsConfirmation() {
        val code = "one\n  two"
        rule.setContent { OrbRichText("Before\n\n```text\n$code\n```\n\nAfter") }
        rule.onNodeWithText("Copy code").performClick()
        rule.onNodeWithText("Copied").assertExists()
        val context = ApplicationProvider.getApplicationContext<Context>()
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        assertEquals(code, clipboard.primaryClip?.getItemAt(0)?.text?.toString())
        rule.mainClock.advanceTimeBy(2000)
        rule.onNodeWithText("Copy code").assertExists()
    }

    @Test fun dismissesOnceOnDoubleTapAndLeavesChildClicksAlone() {
        var dismissed = 0
        var clicked = 0
        rule.setContent {
            Box(Modifier.size(200.dp).testTag("history").btwDismissOnDoubleTap(true) { dismissed++ }) {
                Text("Action", modifier = Modifier.orbPressClickable { clicked++ })
            }
        }
        rule.onNodeWithText("Action").performTouchInput { click() }
        rule.runOnIdle {
            assertEquals(1, clicked)
            assertEquals(0, dismissed)
        }
        rule.onNodeWithTag("history").performTouchInput { doubleClick() }
        rule.runOnIdle { assertEquals(1, dismissed) }
    }
}
