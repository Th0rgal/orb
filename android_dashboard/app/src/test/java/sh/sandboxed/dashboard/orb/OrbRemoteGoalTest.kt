package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File
import kotlinx.coroutines.runBlocking

class OrbRemoteGoalTest {
    @Test
    fun matchesSharedEnvelopeFixtures() {
        val specDir = System.getProperty("orb.spec.dir")
        val candidates = listOfNotNull(
            specDir?.let { File(it, "fixtures/remote-goal.json") },
            File("../shared/orb-spec/fixtures/remote-goal.json"),
            File("../../shared/orb-spec/fixtures/remote-goal.json"),
            File("shared/orb-spec/fixtures/remote-goal.json"),
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("Could not locate shared/orb-spec/fixtures/remote-goal.json")
        val root = OrbJSON.dict(OrbJSON.parse(file.readText()))
            ?: error("Invalid remote-goal fixture")
        assertEquals(2, (root["schema_version"] as Number).toInt())
        val cases = root["cases"] as List<*>
        assertFalse(cases.isEmpty())
        for (raw in cases) {
            val fixture = OrbJSON.dict(raw) ?: error("Invalid fixture case")
            val event = OrbJSON.dict(fixture["event"]) ?: error("Missing event")
            assertEquals(fixture["name"] as String, fixture["expected"], OrbRemoteGoal.event(event))
        }
        val projections = root["projection_cases"] as List<*>
        assertFalse(projections.isEmpty())
        for (raw in projections) {
            val fixture = OrbJSON.dict(raw) ?: error("Invalid projection case")
            val name = fixture["name"] as String
            val hasPending = fixture["has_pending_work"] == true
            val phase = OrbRemoteGoal.phase(fixture["status"] as String, fixture["reason"] as String, hasPending)
            assertEquals(name, fixture["phase"], phase)
            assertEquals(name, fixture["label"], OrbRemoteGoal.label(phase, (fixture["iteration"] as Number).toInt()))
        }
        assertEquals(true, OrbRemoteGoal.hasPendingWork(mapOf("live_children_count" to 4)))
        assertEquals(true, OrbRemoteGoal.hasPendingWork(mapOf("continuation" to mapOf("count" to 1, "items" to emptyList<Any>()))))
        assertEquals(false, OrbRemoteGoal.hasPendingWork(mapOf("live_children_count" to 0, "continuation" to mapOf("count" to 0, "items" to emptyList<Any>()))))
    }

    @Test
    fun nativeLaunchChecksFreshFleetBeforeSubmitting() = runBlocking {
        val fleet = OrbSpec.dict("fixtures/native-launch-preflight.json")
        for (raw in fleet["cases"] as List<*>) {
            val row = requireNotNull(OrbJSON.dict(raw))
            val node = row["node"] as String
            var reads = 0
            val error = try {
                OrbNativeLaunch.require(node, row["goal_backend"] as? String) {
                    reads += 1
                    fleet
                }
                null
            } catch (error: OrbError) {
                error.message
            }
            assertEquals(node, row["error"], error)
            assertEquals(node, (row["reads"] as Number).toInt(), reads)
        }
    }

    @Test
    fun projectionStopsAfterTruthfulCompletion() {
        var projection = OrbRemoteGoal.Projection("active", "Ship it", 0)
        projection = OrbRemoteGoal.apply(projection, mapOf("type" to "goal_iteration", "data" to mapOf("status" to "active", "objective" to "Ship it", "iteration" to 2, "summary" to "Progress")))
        assertEquals(2, projection.iteration)
        projection = OrbRemoteGoal.apply(projection, mapOf("type" to "goal_status", "data" to mapOf("status" to "complete")))
        assertEquals("complete", projection.phase)
        projection = OrbRemoteGoal.apply(projection, mapOf("type" to "goal_status", "data" to mapOf("status" to "active")))
        assertEquals("complete", projection.phase)
    }

    @Test
    fun confirmedGoalAnswerStripsStandaloneMarkerOutsideCodeFences() {
        assertEquals("Preflight check passed.\n", OrbRemoteGoal.confirmedGoalAnswer("Preflight check passed.\n\n<!-- GOAL_COMPLETE -->\n"))
        assertEquals("Verified.", OrbRemoteGoal.confirmedGoalAnswer("Verified.\r\n<!-- GOAL_COMPLETE -->\r\n"))
        assertNull(OrbRemoteGoal.confirmedGoalAnswer("```html\n<!-- GOAL_COMPLETE -->\n```"))
        assertNull(OrbRemoteGoal.confirmedGoalAnswer("```md\n<!-- GOAL_COMPLETE -->"))
        assertNull(OrbRemoteGoal.confirmedGoalAnswer("Inline <!-- GOAL_COMPLETE -->"))
        assertNull(OrbRemoteGoal.confirmedGoalAnswer("<!-- GOAL_COMPLETE -->\nMore text"))
    }
}
