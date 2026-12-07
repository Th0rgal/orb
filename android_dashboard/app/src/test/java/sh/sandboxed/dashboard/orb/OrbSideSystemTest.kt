package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbSideSystemTest {
    @Test fun bonsaiHealthMapsStartingStateToLoadingPhase() {
        val status = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","state":"starting","phase":"idle","backend":"tri-v2-npu","batt_c":29.4,"tok_s":0.0}"""
        )
        assertNotNull(status)
        assertTrue(status!!.isActive)
        assertEquals("loading", status.phase)
        assertEquals("Loading model…", status.formatWorkingLabel())
        assertEquals("NPU · 29°C", status.formatTelemetryBadge())
    }

    @Test fun bonsaiHealthMapsPrefillAndDecodingPhases() {
        val prefill = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","state":"ready","phase":"prefill","backend":"npu-v8","batt_c":31.0,"tok_s":0.0}"""
        )!!
        assertTrue(prefill.isActive)
        assertEquals("Prefilling…", prefill.formatWorkingLabel())
        assertEquals("NPU · 31°C", prefill.formatTelemetryBadge())

        val decoding = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","state":"ready","phase":"decoding","backend":"npu-v8","batt_c":33.0,"tok_s":14.25,"tokens_generated":42}"""
        )!!
        assertTrue(decoding.isActive)
        assertEquals("Decoding…", decoding.formatWorkingLabel())
        assertEquals("NPU · 14.3 t/s · 33°C", decoding.formatTelemetryBadge())

        val idle = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","state":"idle","phase":"idle","backend":"npu-v8","batt_c":25.0,"tok_s":0.0}"""
        )!!
        assertFalse(idle.isActive)
    }

    @Test fun pollStateParsesStreamingAndCompletedReplies() {
        val streaming = OrbSideSystem.parsePollStateJson(
            """{"text":"Hello ","done":false,"resumed":false,"activities":[],"exit_code":null,"session_id":"sess-1","error":null}"""
        )!!
        assertEquals("Hello ", streaming.text)
        assertFalse(streaming.done)
        assertNull(streaming.exitCode)
        assertEquals("sess-1", streaming.sessionId)
        assertNull(streaming.error)

        val done = OrbSideSystem.parsePollStateJson(
            """{"text":"Hello world!","done":true,"resumed":false,"activities":[],"exit_code":0,"session_id":"sess-1","error":null}"""
        )!!
        assertEquals("Hello world!", done.text)
        assertTrue(done.done)
        assertEquals(0, done.exitCode)
    }

    @Test fun isLocalMissionDetectsClientAndLocalOriginFlags() {
        assertTrue(OrbSideSystem.isLocalMission(OrbRow("m1", mapOf("local_sync_pending" to true))))
        assertTrue(OrbSideSystem.isLocalMission(OrbRow("m2", mapOf("local_run_active" to true))))
        assertTrue(OrbSideSystem.isLocalMission(OrbRow("m3", mapOf("placement_kind" to "client"))))
        assertFalse(OrbSideSystem.isLocalMission(OrbRow("m4", mapOf("status" to "active"))))
        assertFalse(OrbSideSystem.isLocalMission(null))
    }

    @Test fun resolveLocalModelOmitsLocalNpuOverrideForPi() {
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL))
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "bonsai-local/qwen4-35b-a3b-tri"))
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "local-npu/qwen4-35b-a3b-tri"))
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "ternary-bonsai-2.5-27b"))
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "bonsai-local/ternary-bonsai-2.5-27b"))
        assertEquals("claude-sonnet-4-5", OrbSideSystem.resolveLocalModel("pi", "claude-sonnet-4-5"))
        assertEquals(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL, OrbSideSystem.resolveLocalModel("opencode", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL))
        assertTrue(OrbSideSystem.isLocalNpuModel(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL))
        assertTrue(OrbSideSystem.isLocalNpuModel(OrbSideSystem.LEGACY_BONSAI_MODEL))
        assertFalse(OrbSideSystem.isLocalNpuModel("claude-sonnet-4-5"))
    }

    @Test fun resolveLocalNpuBackendPreservesPiAndOpencode() {
        assertEquals("pi", OrbSideSystem.resolveLocalNpuBackend("pi"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("opencode"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("claudecode"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("codex"))
    }
}
