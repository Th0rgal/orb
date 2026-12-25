package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbSideAgentTest {
    @Test fun sideQueueUsesExplicitIdentityBeforeText() {
        val queue = OrbFollowUpQueue().enqueue("mine", "yes", lastSequence = 20)
        fun remaining(extra: OrbDict): List<String> {
            val event = OrbRow("event", mapOf("sequence" to 21L, "event_type" to "user_message",
                "content" to "Context\n\nCurrent request:\nyes") + extra)
            val parsed = OrbSideAgent.parseTurns("child", listOf(event), active = false, subject = "me")
            return queue.reconciled(parsed.deliveredMessages).rows.map { it.id }
        }
        val mine = listOf("mine")
        val own = mapOf("client_message_id" to "mine")
        assertEquals(mine, remaining(mapOf("client_message_id" to "other")))
        for (invalid in listOf("", " ", 123, true, emptyMap<String, Any>())) {
            assertEquals(mine, remaining(mapOf("client_message_id" to invalid, "event_id" to "mine")))
        }
        assertEquals(mine, remaining(mapOf("data" to mapOf("metadata" to mapOf("client_message_id" to "other")))))
        assertEquals(mine, remaining(own + ("metadata" to mapOf("client_message_id" to "other"))))
        assertEquals(mine, remaining(own + ("mission_id" to "parent")))
        assertEquals(mine, remaining(mapOf("sender_user_id" to "other")))
        assertEquals(mine, remaining(own + ("sender_user_id" to "other")))
        assertEquals(emptyList<String>(), remaining(own + ("sender_user_id" to "me")))
        assertEquals(mine, remaining(own + ("success" to false)))
        assertEquals(mine, remaining(own + ("queued" to true)))
        assertEquals(mine, remaining(own + ("metadata" to mapOf("success" to "false"))))
        assertEquals(mine, remaining(own + ("data" to mapOf("optimistic_local" to true))))
        assertEquals(emptyList<String>(), remaining(own))
        assertEquals(emptyList<String>(), remaining(emptyMap()))
    }

    @Test
    fun btwDefaultsToPiAndThePlanModelWhileCoreOffersIt() {
        assertEquals("pi", OrbSideAgent.DEFAULT_HARNESS)
        val withPlan: OrbDict = mapOf("backends" to mapOf(
            "pi" to listOf(mapOf("value" to "builtin/smart"), mapOf("value" to OrbSideAgent.PLAN_MODEL, "label" to "Gemini 4 Carbon")),
            "opencode" to listOf(mapOf("value" to "google-ai-plan/gemini-4-carbon"))
        ))
        val withoutPlan: OrbDict = mapOf("pi" to listOf(mapOf("value" to "builtin/smart")))
        assertEquals("google-ai-ultra/gemini-4-carbon", OrbSideAgent.defaultModel("pi", withPlan))
        assertEquals("builtin/smart", OrbSideAgent.defaultModel("pi", withoutPlan))
        assertEquals("builtin/smart", OrbSideAgent.defaultModel("pi", emptyMap()))
        assertEquals("builtin/smart", OrbSideAgent.defaultModel("opencode", withPlan))
        assertTrue(OrbSideAgent.prompt("ctx", "Which models?").contains("call get_capabilities first"))
        assertTrue(OrbSideAgent.prompt("ctx", "Push it").contains("call request_full_access instead of saying you cannot"))
        assertFalse(OrbSideAgent.prompt("ctx", "Push it", local = true).contains("request_full_access"))
    }

    @Test
    fun theAutomaticTurnAfterAnApprovalIsNotAQuestion() {
        val live = mapOf("presentation" to "automatic_reminder", "origin" to "time", "delay_seconds" to 0)
        assertTrue(OrbSideAgent.isAutomaticUserEvent("The user approved full access. Continue.", live))
        assertFalse(OrbSideAgent.isAutomaticUserEvent("Continue.", mapOf("presentation" to "user", "origin" to "user")))
    }

    @Test
    fun onlyAKnownReadOnlySessionIsRotated() {
        assertTrue(OrbSideAgent.shouldRotateIdleSession("readonly", 1000, 0L))
        assertFalse(OrbSideAgent.shouldRotateIdleSession("readonly", 0, 0L))
        assertFalse(OrbSideAgent.shouldRotateIdleSession("writer", 1000, 0L))
        assertFalse(OrbSideAgent.shouldRotateIdleSession(null, 1000, 0L))
    }

    @Test
    fun mergeTurnsDeduplicatesCollidingIdsAndBoundsVisibleWindow() {
        val perThread = (0 until 25).map { threadIdx ->
            val count = if (threadIdx == 0) 11 else 10
            (0 until count).map { turnIdx ->
                val globalIdx = threadIdx * 10 + turnIdx
                val seq = if (threadIdx == 24 && turnIdx == 1) 0 else turnIdx
                val stamp = "2026-11-05T%02d:%02d:%02dZ".format((globalIdx / 60) % 24, globalIdx % 60, turnIdx % 60)
                OrbSideAgent.Turn(
                    id = "btw:t$threadIdx:$seq",
                    missionId = "t$threadIdx",
                    question = "Q$globalIdx?",
                    answer = "Checked `<file>` cleanly!```mermaid\nflowchart LR\n  A --> B\n```",
                    narration = listOf("Step $turnIdx"),
                    at = stamp
                )
            }
        }

        val merged = OrbSideAgent.mergeTurns(perThread)
        assertEquals(251, merged.size)
        assertEquals(251, merged.map { it.id }.toSet().size)
        assertTrue(merged.any { it.id == "btw:t24:0#1" })

        val visible0 = OrbTranscriptGates.visibleTurnCount(
            total = merged.size,
            baseLimit = OrbSideAgent.INITIAL_VISIBLE_TURNS,
            expandedSteps = 0,
            stepSize = OrbSideAgent.VISIBLE_TURNS_STEP
        )
        val hidden0 = OrbTranscriptGates.hiddenTurnCount(
            total = merged.size,
            baseLimit = OrbSideAgent.INITIAL_VISIBLE_TURNS,
            expandedSteps = 0,
            stepSize = OrbSideAgent.VISIBLE_TURNS_STEP
        )
        assertEquals(20, visible0)
        assertEquals(231, hidden0)
        assertEquals(
            60,
            OrbTranscriptGates.visibleTurnCount(
                total = merged.size,
                baseLimit = OrbSideAgent.INITIAL_VISIBLE_TURNS,
                expandedSteps = 2,
                stepSize = OrbSideAgent.VISIBLE_TURNS_STEP
            )
        )
    }

    @Test
    fun parseTurnsExtractsConversationalTurnsAndPreservesMaxSequence() {
        val events = listOf(
            OrbRow("e1", mapOf("sequence" to 10L, "event_type" to "user_message", "content" to "Ctx\n\nCurrent request:\nWhy did it fail?", "timestamp" to "2026-11-05T10:00:00Z", "client_message_id" to "c1")),
            OrbRow("e2", mapOf("sequence" to 42L, "event_type" to "assistant_message_canonical", "content" to "Inspecting logs.")),
            OrbRow("e3", mapOf("sequence" to 85L, "event_type" to "assistant_message", "content" to "The socket closed.")),
            OrbRow("e4", mapOf("sequence" to 90L, "event_type" to "user_message", "content" to "Queued?", "metadata" to mapOf("queued" to true)))
        )
        val parsed = OrbSideAgent.parseTurns(
            missionId = "m1",
            events = events,
            active = false
        )
        assertNull(parsed.open)
        assertEquals(1, parsed.turns.size)
        assertEquals("Why did it fail?", parsed.turns[0].question)
        assertEquals("The socket closed.", parsed.turns[0].answer)
        assertEquals(listOf("Inspecting logs."), parsed.turns[0].narration)
        assertTrue("c1" in parsed.deliveredIds)
        assertEquals(90L, parsed.maxSequence)
        assertEquals(
            listOf("user_message", "assistant_message", "assistant_message_canonical"),
            OrbSideAgent.transcriptEventTypes
        )
    }

    @Test
    fun parseTurnsPairsAutoRecoveredAnswerWithOriginalQuestion() {
        val events = listOf(
            OrbRow(
                "e1",
                mapOf(
                    "sequence" to 274L,
                    "event_type" to "user_message",
                    "content" to "<main_conversation_update>\nctx\n</main_conversation_update>\n\nCurrent request:\noù en est le run sur babylon ?\n",
                    "timestamp" to "2026-11-07T04:47:37Z",
                    "event_id" to "8652b679-ee6e-4b49-9429-b09ec99e08a9",
                    "metadata" to mapOf("queued" to false, "source" to "api:prod")
                )
            ),
            OrbRow(
                "e2",
                mapOf(
                    "sequence" to 286L,
                    "event_type" to "assistant_message",
                    "content" to "Remote opencode job 155911be-15b0-4184-a58b-acb8875ac36c on node 'babylon' finished with state 'failed' (exit Some(1)); error: command exited with Some(1)."
                )
            ),
            OrbRow(
                "e3",
                mapOf(
                    "sequence" to 289L,
                    "event_type" to "user_message",
                    "content" to "[Automatic recovery] Inference connection interrupted stopped your previous turn. Resume your work where it stopped, and check the state of anything you had started before continuing. Do not redo finished work.",
                    "timestamp" to "2026-11-07T04:51:10Z",
                    "event_id" to "e2abbfa2-fbba-40e3-a3b1-285e68691620",
                    "metadata" to mapOf("queued" to false, "source" to "api:usage-limit-replay")
                )
            ),
            OrbRow(
                "e4",
                mapOf(
                    "sequence" to 301L,
                    "event_type" to "assistant_message",
                    "content" to "Oui, ça a nettement progressé ces deux dernières heures sur babylon."
                )
            )
        )
        val parsed = OrbSideAgent.parseTurns(missionId = "fc153ce6", events = events, active = false)
        assertNull(parsed.open)
        assertEquals(1, parsed.turns.size)
        assertEquals("btw:fc153ce6:274", parsed.turns[0].id)
        assertEquals("où en est le run sur babylon ?", parsed.turns[0].question)
        assertEquals("Oui, ça a nettement progressé ces deux dernières heures sur babylon.", parsed.turns[0].answer)
        assertEquals(listOf("8652b679-ee6e-4b49-9429-b09ec99e08a9"), parsed.deliveredMessages.mapNotNull { it.id })
    }
}
