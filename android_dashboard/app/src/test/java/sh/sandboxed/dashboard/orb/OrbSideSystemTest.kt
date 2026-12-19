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
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "qwen4-35b-a3b"))
        assertEquals("", OrbSideSystem.resolveLocalModel("pi", "qwen4-35b-a3b-engram"))
        assertEquals("claude-sonnet-4-5", OrbSideSystem.resolveLocalModel("pi", "claude-sonnet-4-5"))
        assertEquals(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL, OrbSideSystem.resolveLocalModel("opencode", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL))
        assertTrue(OrbSideSystem.isLocalNpuModel(OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL))
        assertTrue(OrbSideSystem.isLocalNpuModel(OrbSideSystem.LEGACY_BONSAI_MODEL))
        assertFalse(OrbSideSystem.isLocalNpuModel("claude-sonnet-4-5"))
    }

    @Test fun defaultLocalNpuModelIsLinferAndAliasesResolve() {
        assertEquals("qwen4-35b-a3b-linfer", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL)
        assertEquals("ternary-bonsai-2.5-27b", OrbSideSystem.LEGACY_BONSAI_MODEL)
        val aliases = listOf(
            "qwen4-35b-a3b-linfer",
            "qwen4-35b-a3b-tri",
            "qwen4-35b-a3b",
            "qwen4-35b-a3b-engram",
            "ternary-bonsai-2.5-27b"
        )
        aliases.forEach { id ->
            assertTrue(OrbSideSystem.LOCAL_NPU_MODEL_ALIASES.contains(id))
            assertTrue(OrbSideSystem.isLocalNpuModel(id))
            assertTrue(OrbSideSystem.isLocalNpuModel(id.uppercase(java.util.Locale.ROOT)))
            assertEquals("", OrbSideSystem.resolveLocalModel("pi", id))
            assertEquals(id, OrbSideSystem.resolveLocalModel("opencode", id))
        }
        assertTrue(OrbSideSystem.isLocalNpuModel("local-npu/qwen4-35b-a3b-linfer"))
        assertTrue(OrbSideSystem.isLocalNpuModel("bonsai-local/qwen4-35b-a3b-engram"))
        assertTrue(OrbSideSystem.isLocalNpuModel("lean-infer/qwen4-35b-a3b-linfer"))
        assertTrue(OrbSideSystem.isLocalNpuModel("linfer/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("openrouter/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("openrouter/bonsai-chat"))
        assertFalse(OrbSideSystem.isLocalNpuModel("qwen/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("gpt-5.4"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery(""))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("linfer"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("bonsai"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("qwen4"))
        assertFalse(OrbSideSystem.matchesLocalNpuQuery("claude-opus"))

        // OpenCode resolves bare local NPU aliases against the device's configured provider-prefixed models.
        val legacyConfigured = listOf("orbrouter/builtin/smart", "bonsai-local/qwen4-35b-a3b-tri")
        assertEquals(
            "bonsai-local/qwen4-35b-a3b-tri",
            OrbSideSystem.resolveLocalModel("opencode", "qwen4-35b-a3b-linfer", legacyConfigured)
        )
        val linferConfigured = listOf("bonsai-local/qwen4-35b-a3b-tri", "linfer/qwen4-35b-a3b-linfer")
        assertEquals(
            "linfer/qwen4-35b-a3b-linfer",
            OrbSideSystem.resolveLocalModel("opencode", "qwen4-35b-a3b-linfer", linferConfigured)
        )
        assertEquals(
            "orbrouter/builtin/smart",
            OrbSideSystem.resolveLocalModel("opencode", "orbrouter/builtin/smart", linferConfigured)
        )
    }

    @Test fun parseLocalLlmHealthRejectsNegativeTokPerSec() {
        val status = OrbSideSystem.parseLocalLlmHealthJson(
            """{"status":"ok","backend":"lean-infer","phase":"decoding","tok_s":-5.0}"""
        )!!
        assertEquals(0.0, status.tokPerSec, 0.001)
        assertEquals("LINFER", status.formatTelemetryBadge())
    }

    @Test fun linferHealthParsesLeanInferFieldsAndOptionalTelemetry() {
        val bare = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","model":"qwen4-35b-a3b-linfer","aliases":["qwen4-35b-a3b","qwen4-35b-a3b-engram"],"backend":"lean-infer","mtp_max_width":8,"prefix_cache_entries":0}"""
        )!!
        assertEquals("ok", bare.status)
        assertEquals("qwen4-35b-a3b-linfer", bare.model)
        assertEquals("lean-infer", bare.backend)
        assertEquals(8, bare.mtpMaxWidth)
        assertEquals(0, bare.prefixCacheEntries)
        assertEquals("idle", bare.phase)
        assertFalse(bare.isActive)
        assertEquals("LINFER", bare.formatTelemetryBadge())

        val live = OrbSideSystem.parseLocalLlmHealthJson(
            """{"status":"ok","model":"qwen4-35b-a3b-linfer","backend":"lean-infer","mtp_max_width":8,"prefix_cache_entries":3,"phase":"decoding","state":"ready","tok_s":18.26,"batt_c":41.2,"thermal_tier":"fair","tokens_generated":120}"""
        )!!
        assertTrue(live.isActive)
        assertEquals("decoding", live.phase)
        assertEquals(18.26, live.tokPerSec, 0.001)
        assertEquals(41, live.battC)
        assertEquals("fair", live.thermalTier)
        assertEquals(120, live.tokensGenerated)
        assertEquals(3, live.prefixCacheEntries)
        assertEquals("Decoding…", live.formatWorkingLabel())
        assertEquals("LINFER · 18.3 t/s · 41°C", live.formatTelemetryBadge())
    }

    @Test fun legacyBonsaiHealthRemainsCompatible() {
        val status = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","state":"ready","phase":"decoding","backend":"tri-v2-npu","model":"ternary-bonsai-2.5-27b","batt_c":36,"tok_s":9.04,"tokens_generated":7}"""
        )!!
        assertEquals("ok", status.status)
        assertEquals("ternary-bonsai-2.5-27b", status.model)
        assertEquals("tri-v2-npu", status.backend)
        assertNull(status.mtpMaxWidth)
        assertEquals("Decoding…", status.formatWorkingLabel())
        assertEquals("NPU · 9.0 t/s · 36°C", status.formatTelemetryBadge())

        val blankBackend = OrbSideSystem.parseBonsaiHealthJson(
            """{"status":"ok","phase":"idle","state":"idle","tok_s":0}"""
        )!!
        assertEquals("tri-v2-npu", blankBackend.backend)
        assertEquals("NPU", blankBackend.formatTelemetryBadge())
        assertNull(OrbSideSystem.parseBonsaiHealthJson(""))
        assertNull(OrbSideSystem.parseBonsaiHealthJson("not-json"))
    }

    @Test fun resolveLocalNpuBackendPreservesPiAndOpencode() {
        assertEquals("pi", OrbSideSystem.resolveLocalNpuBackend("pi"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("opencode"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("claudecode"))
        assertEquals("opencode", OrbSideSystem.resolveLocalNpuBackend("codex"))
    }
}
