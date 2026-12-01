package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class OrbAccountActionTest {
    private val fixture = OrbSpec.dict("fixtures/account-verification-action.json")
    private val resolution = OrbJSON.dict(fixture["resolution"])!!
    private val providers = OrbJSON.dictList(resolution["providers"])
    private val usage = OrbJSON.dict(resolution["usage"])!!

    @Test
    fun resolvesSharedFixtureCases() {
        val cases = OrbJSON.dictList(resolution["cases"])
        check(cases.size >= 6)
        for (c in cases) {
            val event = OrbJSON.dict(c["event"])
            val action = OrbAccountAction.from(event?.get("account_action"))
            val url = OrbAccountAction.verificationUrl(
                action, providers, action?.let { OrbJSON.dict(usage[it.providerId]) }, c["is_admin"] == true
            )
            assertEquals(OrbJSON.str(c, "name"), c["url"], url)
        }
    }

    @Test
    fun retriesWithTheDesktopResumePrompt() {
        assertEquals(OrbJSON.str(fixture, "retry_prompt"), OrbAccountAction.RETRY_PROMPT)
    }

    @Test
    fun readsTheLatestTurnsActionFromLiveAndStoredEvents() {
        val payload = OrbJSON.dict(OrbJSON.dictList(fixture["core_events"]).first()["payload"])!!
        val action = OrbAccountAction.from(payload["account_action"])!!
        val user = OrbRow("u1", mapOf("event_type" to "user_message", "content" to "Fix the build"))
        val live = OrbRow("e1", mapOf("type" to "error") + payload)
        val stored = OrbRow("e2", mapOf("event_type" to "error", "content" to payload["message"], "metadata" to mapOf("account_action" to payload["account_action"])))
        assertEquals(action, OrbAccountAction.latestTurn(listOf(user, live)))
        assertEquals(action, OrbAccountAction.latestTurn(listOf(user, stored)))
        // A newer turn hides the older turn's action; a plain error has none.
        assertNull(OrbAccountAction.latestTurn(listOf(stored, user)))
        assertNull(OrbAccountAction.latestTurn(listOf(user, OrbRow("e3", mapOf("event_type" to "error", "content" to "boom")))))
    }
}
