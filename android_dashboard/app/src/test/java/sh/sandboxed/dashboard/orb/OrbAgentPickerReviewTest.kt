package sh.sandboxed.dashboard.orb

import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp")
class OrbAgentPickerReviewTest {
    @get:Rule val rule = createComposeRule()

    @Test fun explicitReviewIsReachableEvenWithEmptyAgentCatalog() {
        var reviews = 0
        val review = "Set aside unreadable transfer"
        rule.setContent {
            OrbAgentPickerSheet(
                backends = emptyList(), workspaces = emptyList(), providers = emptyList(), repositories = emptyList(),
                selectedBackend = "", onSelectBackend = {}, selectedModel = "", onSelectModel = {},
                selectedWorkspaceId = "", onSelectWorkspaceId = {}, selectedAccount = "", onSelectAccount = {},
                selectedRepo = "", onSelectRepo = {}, selectedGitRef = "", onSelectGitRef = {},
                selectedConfigProfile = "", onSelectConfigProfile = {}, existing = true, locked = true,
                reviewAction = review, onTransfer = { reviews++ }, onDismiss = {}
            )
        }
        rule.onNodeWithText("Retry transfer").assertDoesNotExist()
        rule.onNodeWithText(review).assertIsEnabled().performClick()
        rule.runOnIdle { assertEquals(1, reviews) }
    }
}
