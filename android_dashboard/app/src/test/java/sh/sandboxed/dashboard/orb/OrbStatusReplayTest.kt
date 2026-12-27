package sh.sandboxed.dashboard.orb

import org.junit.Assert.*
import org.junit.Test

class OrbStatusReplayTest {
    private val waiting = OrbRow("m", mapOf(
        "state_revision" to 329, "run_generation" to 163, "goal_mode" to true,
        "status" to "awaiting_user", "terminal_reason" to "awaiting_wakeup",
        "updated_at" to "2026-12-22T14:15:21Z"
    ))

    @Test
    fun staleAndDuplicateFramesNeverReplaceWaitingMission() {
        val active = mapOf("status" to "active", "run_generation" to 163)
        repeat(20) { i ->
            assertNull(OrbMissionTree.statusUpdate(waiting, active + ("state_revision" to 328 + i % 2)))
        }
        val deliveredLater = active + ("at" to "2026-12-22T14:15:22Z")
        assertNull(OrbMissionTree.statusUpdate(waiting, deliveredLater))
        assertNull(OrbMissionTree.statusUpdate(waiting, deliveredLater + ("state_revision" to 329)))
        assertNull(OrbMissionTree.statusUpdate(waiting, active))
        assertNull(OrbMissionTree.statusUpdate(waiting, active + ("at" to "2026-12-22T14:15:20Z")))
        assertNull(OrbMissionTree.statusUpdate(waiting, active + ("run_generation" to 162) + ("state_revision" to 330)))
        val newer = requireNotNull(OrbMissionTree.statusUpdate(waiting, active + ("state_revision" to 330)))
        assertSame(newer, OrbMissionTree.newestMission(waiting, newer))
        assertSame(newer, OrbMissionTree.newestMission(newer, waiting))
        assertNull(newer.str("terminal_reason"))
        assertTrue(newer.bool("goal_mode") == true)
        assertEquals("Goal in progress", OrbRemoteGoal.displayLabel("active", newer))
    }

    @Test
    fun waitingRetainsStopAndNeverOverridesTerminalLabel() {
        val phase = OrbRemoteGoal.phase(waiting.str("status"), waiting.str("terminal_reason"))
        assertEquals("active", phase)
        assertEquals("Goal waiting for scheduled wakeup", OrbRemoteGoal.displayLabel(phase, waiting))
        assertEquals("Goal complete", OrbRemoteGoal.displayLabel("complete", waiting))
        val background = OrbRow("m", mapOf("status" to "waiting_background"))
        assertEquals("Goal waiting for background work", OrbRemoteGoal.displayLabel("active", background))
    }
}
