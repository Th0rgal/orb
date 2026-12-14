package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

class OrbConversationHistoryTest {
    @Test fun queuedAttachmentEchoUsesWireContentBeforePresentation() {
        val uuid = "12345678-1234-1234-1234-123456789abc"
        val raw = "Please review this.\n\n<!-- paloma:attachment:$uuid -->\nAttached context: read `.paloma/messages/$uuid/.paloma/attach.md` (paths in that manifest are relative to `.paloma/messages/$uuid`)."
        val pending = OrbConversationHistory.optimisticUser("local-sendnow-q", "m", raw)
        val echo = OrbRow("42", mapOf("role" to "user", "mission_id" to "m", "content" to raw))
        val other = echo.copy(raw = echo.raw + ("content" to raw.replace(uuid, "99999999-1234-1234-1234-123456789abc")))
        assertEquals(listOf(pending, other), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(other)))
        assertEquals(listOf(echo), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(echo)))
        val event = echo.copy(raw = echo.raw + mapOf("event_type" to "user_message", "sequence" to 42))
        assertEquals(raw, OrbConversationHistory.merge(listOf(pending), listOf(event)).single().str("content"))
    }

    @Test fun scopedLaunchIgnoresAncestorEchoWhileStreaming() {
        val launch = OrbConversationHistory.optimisticUser("local-launch", null, "same", "local-only")
        assertEquals(null, launch.str("client_message_id"))
        val pending = launch.copy(raw = launch.raw + ("mission_id" to "created"))
        val ancestor = OrbRow("42", mapOf("role" to "user", "mission_id" to "ancestor", "content" to "same",
            "sequence" to 42, "event_type" to "user_message"))
        assertEquals(listOf(pending.id, ancestor.id), OrbConversationHistory.merge(listOf(pending), listOf(ancestor)).map { it.id })
    }

    @Test fun createdMissionEchoReplacesOneUnscopedLaunchOrSendNow() {
        val fields = mapOf("role" to "user", "content" to "start")
        val echo = OrbRow("42", fields + ("mission_id" to "created"))
        for (id in listOf("local-launch", "local-sendnow-q")) {
            val pending = OrbRow(id, fields)
            assertEquals(listOf(echo), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(echo), "created"))
            assertEquals(listOf(pending, echo), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(echo), "other"))
            assertEquals(listOf(echo), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(echo)))
        }
    }
    @Test fun aggregateCacheCannotAdvanceAnotherMissionsCursor() {
        val rows = listOf(
            OrbRow("ancestor", mapOf("mission_id" to "ancestor", "sequence" to 1000)),
            OrbRow("current", mapOf("mission_id" to "current", "sequence" to 20))
        )
        val saved = OrbConversationHistory.forMission(rows, "current")
        assertEquals(20, saved.maxOf { it.int("sequence")!! })
        val reply = OrbRow("reply", mapOf("mission_id" to "current", "sequence" to 21, "event_type" to "assistant_message", "content" to "new reply"))
        assertEquals(listOf(20, 21), OrbConversationHistory.merge(saved, listOf(reply)).map { it.int("sequence") })
    }
    @Test fun continuationMissionsKeepSeparateSequenceSpaces() {
        fun message(mission: String, seq: Int, text: String) = OrbRow("$mission-$seq", mapOf("mission_id" to mission, "sequence" to seq, "role" to "assistant", "content" to text))
        val history = listOf(message("first", 1, "first answer"), message("next", 1, "next answer"))
        val event = OrbRow("event", mapOf("mission_id" to "next", "sequence" to 2, "event_type" to "user_message", "content" to "follow up"))
        assertEquals(listOf("first answer", "next answer", "follow up"), OrbConversationHistory.merge(history, listOf(event)).map { it.str("content") })
    }
    @Test fun matchingEchoMayOmitMissionButCannotContradictIt() {
        val pending = OrbRow("local-one", mapOf("role" to "user", "mission_id" to "m",
            "content" to "same", "client_message_id" to "one"))
        val wire = mapOf("role" to "user", "content" to "expanded", "client_message_id" to null, "event_id" to "one")
        for (fields in listOf(wire, wire + ("mission_id" to null))) {
            val row = OrbRow("42", fields)
            assertEquals(listOf(row), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(row)))
        }
        for (fields in listOf(wire + ("mission_id" to "other"), wire + ("data" to mapOf("mission_id" to "other")))) {
            val row = OrbRow("43", fields)
            assertEquals(listOf(pending, row), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(row)))
        }
    }

    @Test fun foreignKeyCannotRetireAnOptimisticCopyOfEqualText() {
        val base = mapOf("mission_id" to "m", "role" to "user", "content" to "same")
        val pending = OrbRow("local-one", base + ("client_message_id" to "one"))
        val foreign = OrbRow("42", base + ("event_id" to "two"))
        assertEquals(listOf(pending, foreign), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(foreign)))
        val nested = OrbRow("42", foreign.raw + ("metadata" to mapOf("client_message_id" to "one")))
        assertEquals(listOf(nested), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(nested)))
        val malformed = OrbRow("42", nested.raw + ("client_message_id" to "other"))
        assertEquals(listOf(pending, malformed), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(malformed)))
        val mine = OrbRow("43", base + mapOf("event_id" to "one", "content" to "expanded"))
        assertEquals(listOf(mine), OrbConversationHistory.preserveOptimistic(listOf(pending), listOf(mine)))
    }

    @Test fun preserveOptimisticKeepsPendingReplyAcrossStaleHistoryRefresh() {
        val u1 = OrbRow("m1-1", mapOf("mission_id" to "m1", "sequence" to 1, "role" to "user", "content" to "hello"))
        val a1 = OrbRow("m1-2", mapOf("mission_id" to "m1", "sequence" to 2, "role" to "assistant", "content" to "previous response"))
        val opt = OrbRow("local-1", mapOf("mission_id" to "m1", "role" to "user", "content" to "my follow-up", "optimistic_local" to true))
        val afterStaleRefresh = OrbConversationHistory.preserveOptimistic(listOf(u1, a1, opt), listOf(u1, a1))
        assertEquals(listOf("hello", "previous response", "my follow-up"), afterStaleRefresh.map { it.str("content") })

        val u2 = OrbRow("m1-3", mapOf("mission_id" to "m1", "sequence" to 3, "role" to "user", "content" to "my follow-up"))
        val afterDelivered = OrbConversationHistory.preserveOptimistic(afterStaleRefresh, listOf(u1, a1, u2))
        assertEquals(listOf("hello", "previous response", "my follow-up"), afterDelivered.map { it.str("content") })
        assertEquals(listOf(1, 2, 3), afterDelivered.map { it.int("sequence") })
    }
    @Test fun preserveOptimisticKeepsIdenticalRepeatReplyUntilDelivered() {
        val u1 = OrbRow("m1-1", mapOf("mission_id" to "m1", "sequence" to 1, "role" to "user", "content" to "ok"))
        val a1 = OrbRow("m1-2", mapOf("mission_id" to "m1", "sequence" to 2, "role" to "assistant", "content" to "first"))
        val opt = OrbRow("local-2", mapOf("mission_id" to "m1", "role" to "user", "content" to "ok", "optimistic_local" to true))
        val afterStale = OrbConversationHistory.preserveOptimistic(listOf(u1, a1, opt), listOf(u1, a1))
        assertEquals(listOf("ok", "first", "ok"), afterStale.map { it.str("content") })
    }
    @Test fun mergeSupersedesOptimisticAndAcceptsFollowingAssistantEvent() {
        val u1 = OrbRow("m1-1", mapOf("mission_id" to "m1", "sequence" to 1, "role" to "user", "content" to "hello"))
        val a1 = OrbRow("m1-2", mapOf("mission_id" to "m1", "sequence" to 2, "role" to "assistant", "content" to "hi"))
        val opt = OrbRow("local-3", mapOf("mission_id" to "m1", "role" to "user", "content" to "next question", "optimistic_local" to true))
        val u2Ev = OrbRow("ev-3", mapOf("mission_id" to "m1", "sequence" to 3, "event_type" to "user_message", "content" to "next question"))
        val a2Ev = OrbRow("ev-4", mapOf("mission_id" to "m1", "sequence" to 4, "event_type" to "assistant_message", "content" to "new answer"))
        val afterUser = OrbConversationHistory.merge(listOf(u1, a1, opt), listOf(u2Ev))
        assertEquals(listOf(1, 2, 3), afterUser.map { it.int("sequence") })
        val afterAssistant = OrbConversationHistory.merge(afterUser, listOf(a2Ev))
        assertEquals(listOf("hello", "hi", "next question", "new answer"), afterAssistant.map { it.str("content") })
        assertEquals(listOf(1, 2, 3, 4), afterAssistant.map { it.int("sequence") })
    }
    @Test fun localOriginRowsAreNotTreatedAsOptimistic() {
        val originRow = OrbRow("local-origin-m1-0", mapOf("role" to "user", "content" to "saved"))
        assertEquals(false, OrbConversationHistory.isOptimisticLocal(originRow))
    }
    @Test fun sharedFixtures() {
        val file = generateSequence(File(requireNotNull(System.getProperty("user.dir")))) { it.parentFile }
            .map { File(it, "shared/orb-spec/fixtures/conversation-history.json") }.first { it.exists() }
        for (raw in OrbJSON.parse(file.readText()) as List<*>) {
            val fixture = OrbJSON.dict(raw)!!
            fun rows(key: String) = (fixture[key] as List<*>).mapIndexed { index, row -> OrbRow("$index", OrbJSON.dict(row)!!) }
            assertEquals(fixture["name"].toString(), fixture["expected"], OrbConversationHistory.visible(OrbConversationHistory.merge(rows("history"), rows("events"))).map { it.str("content") })
            val displayed = OrbTimelineBuilder.build(rows("history"), rows("events"), "", false, null).mapNotNull { turn -> when (turn) {
                is OrbTurn.User -> turn.text
                is OrbTurn.Assistant -> turn.text
                else -> null
            } }
            assertEquals(fixture["name"].toString(), fixture["expected"], displayed)
        }
    }
}
