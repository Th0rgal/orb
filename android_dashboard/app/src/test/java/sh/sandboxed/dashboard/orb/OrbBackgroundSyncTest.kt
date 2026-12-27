package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Replays `shared/orb-spec/fixtures/background-sync-policy.json` and verifies direct
 * in-memory reduction of live `/api/control/sync` WebSocket frames into `OrbRow` events.
 */
class OrbBackgroundSyncTest {
    @Test fun btwOnlyAppendsExplicitDeltasAndRejectsLateFrames() {
        fun row(seq: Long, type: String) = OrbRow(mapOf("sequence" to seq, "event_type" to type, "content" to "old "))
        val events = listOf(row(1, "user_message"), row(2, "text_delta"))
        val delta = mapOf("mode" to "delta", "delta" to "text")
        assertEquals("old text", OrbLiveEventReducer.btwText(events, delta, false))
        assertEquals("new", OrbLiveEventReducer.btwText(events, mapOf("content" to "new"), false))
        assertEquals(null, OrbLiveEventReducer.btwText(emptyList(), delta, true))
        for (type in listOf("assistant_message", "assistant_message_canonical")) {
            val closed = events + row(3, type)
            assertEquals(null, OrbLiveEventReducer.btwText(closed, delta, false))
            assertEquals("text", OrbLiveEventReducer.btwText(closed + row(4, "user_message"), delta, true))
        }
    }

    private fun loadFixture(): OrbDict {
        val specDir = System.getProperty("orb.spec.dir")
        val candidates = listOfNotNull(
            specDir?.let { File(it, "fixtures/background-sync-policy.json") },
            File("../shared/orb-spec/fixtures/background-sync-policy.json"),
            File("../../shared/orb-spec/fixtures/background-sync-policy.json"),
            File("shared/orb-spec/fixtures/background-sync-policy.json"),
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("Could not locate shared/orb-spec/fixtures/background-sync-policy.json")
        return OrbJSON.dict(OrbJSON.parse(file.readText()))
            ?: error("Invalid JSON in background-sync-policy.json")
    }

    @Test
    fun matchesSharedConstantsAndNormalization() {
        val root = loadFixture()
        val constants = OrbJSON.dict(root["constants"])!!
        assertEquals((constants["maxWarmMissions"] as Number).toInt(), OrbBackgroundSyncPolicy.MAX_WARM_MISSIONS)
        assertEquals((constants["maxPayloadBytes"] as Number).toInt(), OrbReadCache.RESULT_KEEP_CHARS)
        assertEquals((constants["highRttThresholdMs"] as Number).toInt(), OrbBackgroundSyncPolicy.RTT_SLOW_THRESHOLD_MS)
        assertEquals((constants["highRttConsecutiveTrips"] as Number).toInt(), OrbBackgroundSyncPolicy.RTT_SLOW_STREAK_TO_PAUSE)
        assertEquals((constants["lowRttThresholdMs"] as Number).toInt(), OrbBackgroundSyncPolicy.RTT_FAST_THRESHOLD_MS)
        assertEquals((constants["lowRttConsecutiveRecover"] as Number).toInt(), OrbBackgroundSyncPolicy.RTT_FAST_STREAK_TO_RESUME)
        assertEquals((constants["recoveryCooldownMs"] as Number).toLong(), OrbBackgroundSyncPolicy.RESUME_COOLDOWN_MS)
        assertEquals((constants["disconnectWindowMs"] as Number).toLong(), OrbBackgroundSyncPolicy.DISCONNECT_WINDOW_MS)
        assertEquals((constants["disconnectBurstTrips"] as Number).toInt(), OrbBackgroundSyncPolicy.DISCONNECT_BURST_TO_PAUSE)

        val normCases = OrbJSON.dictList(root["normalization"])
        assertTrue(normCases.isNotEmpty())
        for (c in normCases) {
            val expected = OrbJSON.str(c, "expected")!!
            assertEquals(expected, OrbBackgroundSyncPolicy.normalizeMode(c["input"]).wireValue)
        }
    }

    @Test
    fun replaysSharedStateTransitions() {
        val root = loadFixture()
        val transitions = OrbJSON.dictList(root["stateTransitions"])
        assertFalse(transitions.isEmpty())

        for (tc in transitions) {
            val name = OrbJSON.str(tc, "name")!!
            var state = OrbBackgroundSyncPolicy.initialState(
                mode = OrbBackgroundSyncPolicy.normalizeMode(tc["mode"]),
                dataSaver = false,
            )
            for (ev in OrbJSON.dictList(tc["events"])) {
                state = when (val kind = OrbJSON.str(ev, "type")) {
                    "mode" -> OrbBackgroundSyncPolicy.reduce(
                        state,
                        OrbBackgroundSyncEvent.SetMode(OrbBackgroundSyncPolicy.normalizeMode(ev["mode"]))
                    )
                    "network" -> OrbBackgroundSyncPolicy.reduce(
                        state,
                        OrbBackgroundSyncEvent.SetDataSaver(
                            OrbJSON.bool(ev, "dataSaver") == true || OrbJSON.bool(ev, "slowLink") == true
                        )
                    )
                    "pong" -> OrbBackgroundSyncPolicy.reduce(
                        state,
                        OrbBackgroundSyncEvent.PingRtt(
                            rttMs = (ev["rttMs"] as Number).toInt(),
                            atMs = (ev["nowMs"] as Number).toLong(),
                        )
                    )
                    "lagged" -> OrbBackgroundSyncPolicy.reduce(
                        state,
                        OrbBackgroundSyncEvent.StreamLagged((ev["nowMs"] as Number).toLong())
                    )
                    "disconnect" -> OrbBackgroundSyncPolicy.reduce(
                        state,
                        OrbBackgroundSyncEvent.UnexpectedDisconnect((ev["nowMs"] as Number).toLong())
                    )
                    else -> error("Unknown fixture event $kind in $name")
                }
            }
            val expected = OrbJSON.dict(tc["expected"])!!
            assertEquals(name, OrbJSON.bool(expected, "active"), state.active)
            assertEquals(name, OrbJSON.str(expected, "reason"), state.reason)
        }
    }

    @Test
    fun replaysSharedWarmSelectionCases() {
        val root = loadFixture()
        val cases = OrbJSON.dictList(root["warmSelection"])
        assertFalse(cases.isEmpty())

        for (wc in cases) {
            val name = OrbJSON.str(wc, "name")!!
            val knownBtwMap = LinkedHashMap<String, String>()
            OrbJSON.dict(wc["btwByParent"])?.forEach { (k, v) ->
                if (v is String) knownBtwMap[k] = v
            }
            val selection = OrbBackgroundSyncPolicy.selectWarmMissionIds(
                backgroundActive = OrbJSON.bool(wc, "backgroundActive") == true,
                maxWarm = (wc["maxWarm"] as Number).toInt(),
                focusedIds = OrbJSON.strList(wc, "focusedIds"),
                liveIds = OrbJSON.strList(wc, "liveIds"),
                recentIds = OrbJSON.strList(wc, "recentIds"),
                knownBtwByParent = knownBtwMap,
                focusedBtwParents = OrbJSON.strList(wc, "openBtwParentIds"),
            )
            assertEquals(name, OrbJSON.strList(wc, "expectedMissionIds"), selection.allStreamIds)
        }
    }

    @Test
    fun reducesLiveStreamFramesDirectlyWithoutHttpReload() {
        val mid = "m-android-live"
        val u1 = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "user_message",
            mapOf("id" to "u-1", "sequence" to 1L, "content" to "Run gradle test", "queued" to false)
        )
        val tc = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "tool_call",
            mapOf("sequence" to 2L, "tool_call_id" to "tc-1", "name" to "bash", "args" to mapOf("command" to "./gradlew test"))
        )
        val oversized = "z".repeat(8192)
        val tr = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "tool_result",
            mapOf("sequence" to 3L, "tool_call_id" to "tc-1", "name" to "bash", "result" to oversized, "is_error" to false)
        )
        val a4 = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "assistant_message",
            mapOf("id" to "a-4", "sequence" to 4L, "content" to "All unit tests passed.", "success" to true)
        )
        assertNotNull(u1)
        assertNotNull(tc)
        assertNotNull(tr)
        assertNotNull(a4)
        assertEquals(OrbReadCache.RESULT_KEEP_CHARS, tr!!.str("content")!!.length)

        val mergedEvents = OrbLiveEventReducer.mergeMissionEvents(emptyList(), listOf(u1!!, tc!!, tr, a4!!))
        assertEquals(4, mergedEvents.size)

        val history = OrbConversationHistory.visible(OrbConversationHistory.merge(emptyList(), mergedEvents))
        assertEquals(2, history.size)
        assertEquals("Run gradle test", history[0].str("content"))
        assertEquals("All unit tests passed.", history[1].str("content"))
    }

    @Test
    fun disambiguatesDuplicateBtwQuestionsAcrossReconciles() {
        val firstTurn = OrbSideAgent.Turn(
            id = "btw:3d7b16e7:83",
            missionId = "3d7b16e7",
            question = "and now?",
            answer = "First status.",
            at = "2026-11-04T19:21:00Z"
        )
        val secondAskedAtMs = OrbJSON.dateEpochMs("2026-11-04T20:07:00Z")
        assertNotNull(secondAskedAtMs)
        assertFalse(
            OrbSideAgent.doesTurnAnswerPending(
                question = "and now?",
                localAskedAtMs = secondAskedAtMs,
                reconciledTurns = listOf(firstTurn),
                priorTurns = listOf(firstTurn)
            )
        )
        assertFalse(
            OrbSideAgent.doesTurnAnswerPending(
                question = "and now?",
                localAskedAtMs = secondAskedAtMs,
                reconciledTurns = listOf(firstTurn),
                priorTurns = emptyList()
            )
        )
        val secondTurn = OrbSideAgent.Turn(
            id = "btw:3d7b16e7:98",
            missionId = "3d7b16e7",
            question = "and now?",
            answer = "Second status.",
            at = "2026-11-04T20:07:30Z"
        )
        assertTrue(
            OrbSideAgent.doesTurnAnswerPending(
                question = "and now?",
                localAskedAtMs = secondAskedAtMs,
                reconciledTurns = listOf(firstTurn, secondTurn),
                priorTurns = listOf(firstTurn)
            )
        )
    }

    @Test
    fun replaysSharedClientLinkGovernorFixtures() {
        val specDir = System.getProperty("orb.spec.dir")
        val candidates = listOfNotNull(
            specDir?.let { File(it, "fixtures/client-link-governor.json") },
            File("../shared/orb-spec/fixtures/client-link-governor.json"),
            File("../../shared/orb-spec/fixtures/client-link-governor.json"),
            File("shared/orb-spec/fixtures/client-link-governor.json"),
        )
        val file = candidates.firstOrNull { it.exists() }
            ?: error("Could not locate shared/orb-spec/fixtures/client-link-governor.json")
        val root = OrbJSON.dict(OrbJSON.parse(file.readText()))
            ?: error("Invalid JSON in client-link-governor.json")

        val ewmaCases = OrbJSON.dictList(root["rtt_ewma_cases"])
        assertFalse(ewmaCases.isEmpty())
        for (c in ewmaCases) {
            val name = OrbJSON.str(c, "name")!!
            val expected = OrbJSON.dict(c["expected"])!!
            val res = OrbKernel.rttEwmaStep(
                srttMs = (c["srtt_ms"] as Number).toInt(),
                rttVarMs = (c["rtt_var_ms"] as Number).toInt(),
                sampleMs = (c["sample_ms"] as Number).toInt(),
            )
            assertEquals(name, (expected["next_srtt_ms"] as Number).toInt(), res.srttMs)
            assertEquals(name, (expected["next_rtt_var_ms"] as Number).toInt(), res.rttVarMs)
        }

        val budgetCases = OrbJSON.dictList(root["link_budget_cases"])
        assertFalse(budgetCases.isEmpty())
        for (c in budgetCases) {
            val name = OrbJSON.str(c, "name")!!
            val expected = OrbJSON.dict(c["expected"])!!
            val res = OrbKernel.clientLinkBudgetStep(
                srttMs = (c["srtt_ms"] as Number).toInt(),
                rttVarMs = (c["rtt_var_ms"] as Number).toInt(),
                consecutiveFailures = (c["consecutive_failures"] as Number).toInt(),
                isConstrained = (c["is_constrained"] as Number).toInt() != 0,
                p0InFlight = (c["p0_in_flight"] as Number).toInt(),
            )
            assertEquals(name, (expected["p1_cap"] as Number).toInt(), res.p1Cap)
            assertEquals(name, (expected["p2_cap"] as Number).toInt(), res.p2Cap)
            assertEquals(name, (expected["connect_deadline_ms"] as Number).toInt(), res.connectDeadlineMs)
            assertEquals(name, (expected["pong_deadline_ms"] as Number).toInt(), res.pongDeadlineMs)
            assertEquals(name, (expected["wake_pong_deadline_ms"] as Number).toInt(), res.wakePongDeadlineMs)
        }

        val originCases = OrbJSON.dictList(root["candidate_origin_cases"])
        for (c in originCases) {
            val name = OrbJSON.str(c, "name")!!
            val configured = OrbJSON.str(c, "configured_url")!!
            assertEquals(name, OrbJSON.strList(c, "expected"), OrbConnection.candidateEndpoints(configured))
        }
    }

    @Test
    fun retainsStructuredGoalEventsInOpaqueNestedMetadataAndPreservesDeduplication() {
        val mid = "m-android-goal"
        val statusOnly = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "goal_status",
            mapOf("sequence" to 10L, "status" to "active", "revision" to 1)
        )
        assertNotNull(statusOnly)
        assertEquals("", statusOnly!!.raw["content"])
        val meta = statusOnly.dict("metadata")
        assertNotNull(meta)
        val remoteGoal = OrbJSON.dict(meta!!["remote_goal"])
        assertNotNull(remoteGoal)
        assertEquals("active", OrbJSON.str(remoteGoal, "status"))

        val iterEvent = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "goal_iteration",
            mapOf("sequence" to 8L, "summary" to "Iteration 1", "iteration" to 1, "future" to mapOf("value" to 42))
        )
        assertNotNull(iterEvent)
        assertEquals("Iteration 1", iterEvent!!.str("content"))

        val dupStatus = OrbLiveEventReducer.streamFrameToStoredRow(
            mid,
            "goal_status",
            mapOf("sequence" to 10L, "status" to "complete", "revision" to 2)
        )
        assertNotNull(dupStatus)

        val merged = OrbLiveEventReducer.mergeMissionEvents(listOf(statusOnly), listOf(iterEvent, dupStatus!!))
        assertEquals(2, merged.size)
        assertEquals(8, merged[0].int("sequence"))
        assertEquals(10, merged[1].int("sequence"))
        val mergedRemoteGoal = OrbJSON.dict(merged[1].dict("metadata")?.get("remote_goal"))
        assertEquals("complete", OrbJSON.str(mergedRemoteGoal, "status"))
    }
}
