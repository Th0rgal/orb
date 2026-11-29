package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbNotificationBridgeTest {
    private fun pending(vararg labels: String) = OrbInboxPendingInteraction(
        callId = "call-1",
        toolName = "ui_native_request",
        kind = "permission",
        prompt = "Allow?",
        commandPreview = null,
        options = labels.mapIndexed { i, l -> OrbInboxInteractionOption(l, i == 0, mapOf("choice" to l)) }
    )

    @Test
    fun activityLabelsDoNotWakeTheBridge() {
        assertFalse(OrbNotificationBridgePolicy.shouldRefresh("mission_presentation", "mission_activity"))
        assertTrue(OrbNotificationBridgePolicy.shouldRefresh("mission_presentation", "mission_status"))
        assertTrue(OrbNotificationBridgePolicy.shouldRefresh("mission_presentation", null))
        assertTrue(OrbNotificationBridgePolicy.shouldRefresh("stream_lagged", null))
        assertFalse(OrbNotificationBridgePolicy.shouldRefresh("ping", null))
        assertFalse(OrbNotificationBridgePolicy.shouldRefresh(null, null))
    }

    @Test
    fun backoffGrowsAndCaps() {
        assertEquals(2_000L, OrbNotificationBridgePolicy.backoffMs(0))
        assertEquals(4_000L, OrbNotificationBridgePolicy.backoffMs(1))
        assertEquals(60_000L, OrbNotificationBridgePolicy.backoffMs(5))
        assertEquals(60_000L, OrbNotificationBridgePolicy.backoffMs(99))
        assertEquals(2_000L, OrbNotificationBridgePolicy.backoffMs(-3))
    }

    @Test
    fun replyMatchingAnOptionAnswersTheInteraction() {
        val p = pending("Allow once", "Deny")
        assertEquals("Deny", OrbNotificationBridgePolicy.matchOption(p, "  deny ")?.label)
        assertNotNull(OrbNotificationBridgePolicy.matchOption(p, "ALLOW ONCE"))
    }

    @Test
    fun freeTextOrNoInteractionFallsBackToMessage() {
        assertNull(OrbNotificationBridgePolicy.matchOption(pending("Allow once"), "please explain first"))
        assertNull(OrbNotificationBridgePolicy.matchOption(null, "Allow once"))
    }
}
