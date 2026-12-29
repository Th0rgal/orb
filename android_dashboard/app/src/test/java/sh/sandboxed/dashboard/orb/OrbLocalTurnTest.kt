package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Test

class OrbLocalTurnTest {
    @Test fun onlyMatchingCoreLocalFollowupsRequestExecution() {
        fun flag(kind: String, id: String = "fork", backend: String = "codex", node: String = ""): Any? {
            val body = mutableMapOf<String, Any?>("mission_id" to "fork", "content" to "next")
            body.requestLocalTurn(OrbRow(id, mapOf("placement_kind" to kind, "backend" to backend, "remote_node_id" to node)))
            return body["spawn_harness"]
        }
        assertEquals(true, flag("local"))
        for (kind in listOf("managed", "remote", "client", "")) assertEquals(null, flag(kind))
        assertEquals(null, flag("local", "old"))
        assertEquals(null, flag("local", backend = "cloud_hermes"))
        assertEquals(null, flag("local", node = "remote"))
    }
}
