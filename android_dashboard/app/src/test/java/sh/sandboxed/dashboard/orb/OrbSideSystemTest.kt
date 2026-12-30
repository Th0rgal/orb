package sh.sandboxed.dashboard.orb

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.charset.StandardCharsets
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

class OrbSideSystemTest {

    @After
    fun tearDown() {
        OrbSideSystem.directLinferBaseUrl = OrbSideSystem.DIRECT_LINFER_DEFAULT_BASE_URL
        OrbSideSystem.clearDirectStateForTests(disableDiskPersistence = false)
    }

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

    @Test fun isLocalMissionDetectsDirectClientAndLocalOriginFlags() {
        assertTrue(OrbSideSystem.isLocalMission(OrbRow("direct-local-123", emptyMap())))
        assertTrue(OrbSideSystem.isDirectLocalMission(OrbRow("m0", mapOf("direct_local_linfer" to true))))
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

    @Test fun defaultLocalNpuModelIsHereticV3AndAliasesResolve() {
        assertEquals("qwen4-35b-a3b-heretic-v3", OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL)
        assertEquals("Qwen4 35B Heretic · Local", OrbSideSystem.DEFAULT_LOCAL_NPU_LABEL)
        assertEquals("ternary-bonsai-2.5-27b", OrbSideSystem.LEGACY_BONSAI_MODEL)
        val aliases = listOf(
            "qwen4-35b-a3b-heretic-v3",
            "qwen4-35b-a3b-uncensored-heretic-v3",
            "heretic-v3",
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
        assertTrue(OrbSideSystem.isLocalNpuModel("local-npu/qwen4-35b-a3b-heretic-v3"))
        assertTrue(OrbSideSystem.isLocalNpuModel("bonsai-local/qwen4-35b-a3b-engram"))
        assertTrue(OrbSideSystem.isLocalNpuModel("lean-infer/qwen4-35b-a3b-linfer"))
        assertTrue(OrbSideSystem.isLocalNpuModel("linfer/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("openrouter/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("openrouter/bonsai-chat"))
        assertFalse(OrbSideSystem.isLocalNpuModel("qwen/qwen4-35b-a3b"))
        assertFalse(OrbSideSystem.isLocalNpuModel("gpt-5.4"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery(""))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("heretic"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("uncensored"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("linfer"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("bonsai"))
        assertTrue(OrbSideSystem.matchesLocalNpuQuery("qwen4"))
        assertFalse(OrbSideSystem.matchesLocalNpuQuery("claude-opus"))

        val legacyConfigured = listOf("orbrouter/builtin/smart", "bonsai-local/qwen4-35b-a3b-tri")
        assertEquals(
            "bonsai-local/qwen4-35b-a3b-tri",
            OrbSideSystem.resolveLocalModel("opencode", "qwen4-35b-a3b-heretic-v3", legacyConfigured)
        )
        val hereticConfigured = listOf("bonsai-local/qwen4-35b-a3b-tri", "bonsai-local/qwen4-35b-a3b-heretic-v3")
        assertEquals(
            "bonsai-local/qwen4-35b-a3b-heretic-v3",
            OrbSideSystem.resolveLocalModel("opencode", "qwen4-35b-a3b-heretic-v3", hereticConfigured)
        )
        assertEquals(
            "orbrouter/builtin/smart",
            OrbSideSystem.resolveLocalModel("opencode", "orbrouter/builtin/smart", hereticConfigured)
        )
    }

    @Test fun dualLocalModeSelectsDirectPhoneUnlessSideSystemMachineExplicitlyChosen() {
        // Default when selecting Qwen4 35B Heretic · Local: Direct Phone Mode (:8090), 0 SideSystem boot
        assertTrue(
            OrbSideSystem.shouldUseDirectPhoneMode(
                selectedModel = "qwen4-35b-a3b-heretic-v3",
                selectedNodeId = "",
                selectedWorkspaceId = ""
            )
        )
        assertTrue(
            OrbSideSystem.shouldUseDirectPhoneMode(
                selectedModel = "heretic-v3",
                selectedNodeId = "core",
                selectedWorkspaceId = ""
            )
        )
        assertFalse(OrbSideSystem.shouldUseSideSystemLocalMode(selectedNodeId = "core", selectedWorkspaceId = ""))

        // Explicit Machine = SideSystem (Local): Headless SideSystem Workspace Mode (orb-locald)
        assertFalse(
            OrbSideSystem.shouldUseDirectPhoneMode(
                selectedModel = "qwen4-35b-a3b-heretic-v3",
                selectedNodeId = OrbSideSystem.LOCAL_NODE_ID,
                selectedWorkspaceId = ""
            )
        )
        assertTrue(
            OrbSideSystem.shouldUseSideSystemLocalMode(
                selectedNodeId = OrbSideSystem.LOCAL_NODE_ID,
                selectedWorkspaceId = ""
            )
        )

        // Cloud or non-local models do not enter Direct Phone Mode
        assertFalse(
            OrbSideSystem.shouldUseDirectPhoneMode(
                selectedModel = "builtin/smart",
                selectedNodeId = "core",
                selectedWorkspaceId = ""
            )
        )
        assertFalse(
            OrbSideSystem.shouldUseDirectPhoneMode(
                selectedModel = "qwen4-35b-a3b-heretic-v3",
                selectedNodeId = "core",
                selectedWorkspaceId = "",
                isCloudService = true
            )
        )
    }

    @Test fun splitThinkingAndSseDeltaHandleThinkTagsAndReasoningContent() {
        val (partialThink, partialVis) = OrbSideSystem.splitThinkingAndContent("<think>step 1...")
        assertEquals("step 1...", partialThink)
        assertEquals("", partialVis)

        val (closedThink, cleanVis) = OrbSideSystem.splitThinkingAndContent(
            "<think>check kernel bounds</think>\n\nParis is the capital.",
            reasoningField = "router trace"
        )
        assertEquals("router trace\n\ncheck kernel bounds", closedThink)
        assertEquals("Paris is the capital.", cleanVis)

        val delta = OrbSideSystem.parseDirectSseDataLine(
            """{"choices":[{"delta":{"reasoning_content":"let us verify","content":"42"},"finish_reason":null}]}"""
        )
        assertEquals("42", delta.contentDelta)
        assertEquals("let us verify", delta.reasoningDelta)
        assertFalse(delta.done)

        val doneDelta = OrbSideSystem.parseDirectSseDataLine("[DONE]")
        assertTrue(doneDelta.done)
    }

    @Test fun directPhoneModeStreamsSseFollowUpBtwAndHealthWithoutSu() = runBlocking {
        OrbSideSystem.clearDirectStateForTests(disableDiskPersistence = true)
        val capturedRequests = CopyOnWriteArrayList<OrbDict>()
        val server = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
        val acceptThread = thread(isDaemon = true) {
            while (!server.isClosed) {
                val sock = try { server.accept() } catch (_: Throwable) { break }
                thread(isDaemon = true) {
                    sock.use { s ->
                        val inp = s.getInputStream()
                        val reader = BufferedReader(InputStreamReader(inp, StandardCharsets.UTF_8))
                        val reqLine = reader.readLine() ?: return@use
                        val path = reqLine.split(" ").getOrNull(1).orEmpty()
                        var contentLength = 0
                        while (true) {
                            val h = reader.readLine() ?: break
                            if (h.isEmpty()) break
                            if (h.lowercase(java.util.Locale.ROOT).startsWith("content-length:")) {
                                contentLength = h.substringAfter(":").trim().toIntOrNull() ?: 0
                            }
                        }
                        val bodyChars = CharArray(contentLength)
                        var readTotal = 0
                        while (readTotal < contentLength) {
                            val n = reader.read(bodyChars, readTotal, contentLength - readTotal)
                            if (n <= 0) break
                            readTotal += n
                        }
                        val reqBody = String(bodyChars, 0, readTotal)
                        val out = s.getOutputStream()
                        if (path == "/health") {
                            val json = """{"status":"ok","model":"qwen4-35b-a3b-heretic-v3","backend":"lean-infer","state":"ready","phase":"decoding","tok_s":9.42,"batt_c":34.6,"thermal_tier":"burst","mtp_max_width":4,"prefix_cache_entries":2}"""
                            val bytes = json.toByteArray(StandardCharsets.UTF_8)
                            val hdr = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n"
                            out.write(hdr.toByteArray(StandardCharsets.UTF_8))
                            out.write(bytes)
                            out.flush()
                        } else {
                            val reqDict = OrbJSON.dict(OrbJSON.parse(reqBody)).orEmpty()
                            capturedRequests.add(reqDict)
                            val msgs = OrbJSON.dictList(reqDict["messages"])
                            val lastContent = (msgs.lastOrNull()?.get("content") as? String).orEmpty()
                            val replyChunks = when {
                                lastContent.contains("Side question:") -> listOf(
                                    """data: {"choices":[{"delta":{"content":"Side answer: 180s idle unload."}}]}""",
                                    "data: [DONE]"
                                )
                                msgs.size >= 3 -> listOf(
                                    """data: {"choices":[{"delta":{"reasoning_content":"recalling turn 1"}}]}""",
                                    """data: {"choices":[{"delta":{"content":"Follow-up confirmed!"}}]}""",
                                    "data: [DONE]"
                                )
                                else -> listOf(
                                    """data: {"choices":[{"delta":{"content":"<think>analyzing prompt</think>"}}]}""",
                                    """data: {"choices":[{"delta":{"content":"Hello from Razr "}}]}""",
                                    """data: {"choices":[{"delta":{"content":"Heretic-v3!"}}]}""",
                                    "data: [DONE]"
                                )
                            }
                            val sseBytes = replyChunks.joinToString("\n\n", postfix = "\n\n").toByteArray(StandardCharsets.UTF_8)
                            val hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: ${sseBytes.size}\r\nConnection: close\r\n\r\n"
                            out.write(hdr.toByteArray(StandardCharsets.UTF_8))
                            out.write(sseBytes)
                            out.flush()
                        }
                    }
                }
            }
        }
        try {
            val port = server.localPort
            OrbSideSystem.directLinferBaseUrl = "http://127.0.0.1:$port/v1"

            // 1. /health probe & mobile telemetry
            assertTrue(OrbSideSystem.isDirectLinferReachable())
            val health = OrbSideSystem.pollBonsaiHealth()!!
            assertEquals("qwen4-35b-a3b-heretic-v3", health.model)
            assertEquals("burst", health.thermalTier)
            assertEquals(34, health.battC)
            assertEquals("LINFER · 9.4 t/s · 34°C", health.formatTelemetryBadge())

            // 2. Direct Phone Mode Turn 1 (SSE + <think>)
            val launched = OrbSideSystem.launchDirectLocalMission(
                projectSlug = "razr-local",
                prompt = "Say hello locally",
                model = OrbSideSystem.DEFAULT_LOCAL_NPU_MODEL,
                effort = "low",
                title = "Direct Razr test"
            )
            assertTrue(OrbSideSystem.isDirectLocalMission(launched))
            assertTrue(OrbSideSystem.isLocalMission(launched))

            var poll1: OrbSideSystem.LocalPollState? = null
            for (i in 0 until 50) {
                val p = OrbSideSystem.pollLocalRun(launched.id)
                if (p != null && p.done) {
                    poll1 = p
                    break
                }
                delay(30L)
            }
            assertNotNull(poll1)
            assertNull(poll1?.error)
            assertEquals("Hello from Razr Heretic-v3!", poll1?.text)
            assertEquals("analyzing prompt", poll1?.thinking)
            assertEquals("qwen4-35b-a3b-heretic-v3", OrbJSON.str(capturedRequests[0], "model"))
            assertEquals("low", OrbJSON.str(capturedRequests[0], "reasoning_effort"))

            // 3. Multi-turn follow-up preserves conversation history
            val follow = OrbSideSystem.sendDirectLocalFollowUp(
                mission = launched,
                prompt = "Confirm turn 2",
                model = "heretic-v3"
            )
            assertEquals("active", follow.str("status"))
            var poll2: OrbSideSystem.LocalPollState? = null
            for (i in 0 until 50) {
                val p = OrbSideSystem.pollLocalRun(launched.id)
                if (p != null && p.done && p.text == "Follow-up confirmed!") {
                    poll2 = p
                    break
                }
                delay(30L)
            }
            assertNotNull(poll2)
            assertEquals("Follow-up confirmed!", poll2?.text)
            assertEquals("recalling turn 1", poll2?.thinking)
            assertEquals(3, OrbJSON.dictList(capturedRequests[1]["messages"]).size)

            // 4. Direct /btw side question streams against :8090 without touching main history
            val btwTurn = OrbSideSystem.askDirectBtwQuestion(
                parentId = launched.id,
                question = "What is the idle unload timeout?",
                contextTurns = listOf(OrbTurn.User("u1", "Say hello locally", null)),
                priorTurns = emptyList()
            )
            assertEquals("Side answer: 180s idle unload.", btwTurn.answer)
            assertEquals(1, OrbSideSystem.getDirectBtwTurns(launched.id).size)
        } finally {
            server.close()
            acceptThread.join(1000L)
        }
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
            """{"status":"ok","model":"qwen4-35b-a3b-heretic-v3","aliases":["qwen4-35b-a3b-linfer","qwen4-35b-a3b"],"backend":"lean-infer","mtp_max_width":4,"prefix_cache_entries":0}"""
        )!!
        assertEquals("ok", bare.status)
        assertEquals("qwen4-35b-a3b-heretic-v3", bare.model)
        assertEquals("lean-infer", bare.backend)
        assertEquals(4, bare.mtpMaxWidth)
        assertEquals(0, bare.prefixCacheEntries)
        assertEquals("idle", bare.phase)
        assertFalse(bare.isActive)
        assertEquals("LINFER", bare.formatTelemetryBadge())

        val live = OrbSideSystem.parseLocalLlmHealthJson(
            """{"status":"ok","model":"qwen4-35b-a3b-heretic-v3","backend":"lean-infer","mtp_max_width":4,"prefix_cache_entries":3,"phase":"decoding","state":"ready","tok_s":18.26,"batt_c":41.2,"thermal_tier":"cruise","tokens_generated":120}"""
        )!!
        assertTrue(live.isActive)
        assertEquals("decoding", live.phase)
        assertEquals(18.26, live.tokPerSec, 0.001)
        assertEquals(41, live.battC)
        assertEquals("cruise", live.thermalTier)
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
