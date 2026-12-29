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

    @Test fun uncachedReplyUsesTheExistingSettingsRead() = kotlinx.coroutines.runBlocking {
        val body = mutableMapOf<String, Any?>("mission_id" to "fork", "content" to "next")
        val reads = mutableListOf<String>()
        OrbCyberAccess.requireFollowUp("fork", "next", onMission = { body.requestLocalTurn(it) }) { path ->
            reads.add(path)
            mapOf("mission" to mapOf("id" to "fork", "placement_kind" to "local", "backend" to "claudecode"))
        }
        assertEquals(listOf("/api/control/missions/fork?include_history=false"), reads)
        assertEquals(true, body["spawn_harness"])
    }
}
