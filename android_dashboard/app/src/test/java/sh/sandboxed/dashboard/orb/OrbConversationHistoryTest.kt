package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

class OrbConversationHistoryTest {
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
