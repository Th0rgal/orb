package sh.sandboxed.dashboard.orb

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp")
class OrbTranscriptFrameTest {
    @get:Rule val rule = createComposeRule()

    @Test fun cachedBottomIsVisibleWithoutAdvancingAFrame() {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val id = "frame-zero"
        val answer = (1..100).joinToString("\n\n") { "Paragraph $it" }
        val row = OrbRow(mapOf("mission_id" to id, "sequence" to 20, "event_type" to "assistant_message",
            "role" to "assistant", "content" to answer))
        OrbReadCache.saveRowsMemoryOnly("mission_msgs_$id", listOf(row))
        val mission = OrbRow(id, mapOf("id" to id, "status" to "completed", "project" to "demo"))
        rule.mainClock.autoAdvance = false
        rule.setContent {
            OrbConversationPage(core, OrbRow("demo", mapOf("slug" to "demo")), initialMission = mission, onBack = {})
        }
        rule.onNodeWithText("Paragraph 100").assertIsDisplayed()
        rule.onNodeWithText("Paragraph 1").assertDoesNotExist()
    }

    @Test fun twoDozenBackgroundMissionsCreateNoTranscriptSubscriptions() {
        val core = OrbCore.getInstance(ApplicationProvider.getApplicationContext())
        val ids = (1..24).map { "live-$it" }
        ids.forEach { id -> OrbReadCache.saveRowsMemoryOnly("mission_events_$id", listOf(OrbRow(mapOf("sequence" to 1)))) }
        OrbWarmSyncCoordinator.noteLiveMissionIds(core, ids)
        assertTrue(OrbWarmSyncCoordinator.transcriptSubscriptions().isEmpty())
    }
}
