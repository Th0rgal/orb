package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OrbAccountCyberAccessTest {
    private val spec = OrbSpec.dict("fixtures/account-cyber-access.json")

    @Test fun matchesSharedFixture() {
        assertEquals(spec["rule"], OrbAccountCyberAccess.RULE)
        assertEquals(spec["reserved_rule"], OrbAccountCyberAccess.RESERVED_RULE)
        val views = OrbJSON.dictList(spec["views"])
        assertTrue(views.isNotEmpty())
        for (case in views) {
            val name = case["name"] as String
            val e = OrbJSON.dict(case["view"])!!
            assertEquals(name, OrbAccountCyberAccess.View(
                offered = e["offered"] as Boolean,
                badge = e["badge"] as String,
                title = e["title"] as String,
                on = e["on"] as Boolean,
                detail = e["detail"] as String,
                reserved = e["reserved"] as Boolean,
                reserveTitle = e["reserveTitle"] as String,
            ), OrbAccountCyberAccess.accountCyberAccessView(case["payload"]))
        }
    }

    @Test fun subtitleShowsTheMarkAndTheReserve() {
        val marked = mapOf("access" to "daybreak", "available" to "daybreak", "source" to "operator")
        assertEquals("Daybreak", OrbAccountCyberAccess.subtitleBadge(marked))
        assertEquals("Daybreak only", OrbAccountCyberAccess.subtitleBadge(marked + ("reserved" to true)))
        assertEquals("", OrbAccountCyberAccess.subtitleBadge(mapOf("access" to "none", "available" to "cvp")))
        assertEquals("", OrbAccountCyberAccess.subtitleBadge(null))
        val row = OrbRow(mapOf("id" to "a", "provider_type" to "openai", "enabled" to true,
            "cyber_access" to marked + ("reserved" to true)))
        assertTrue(providerStatusSubtitle(row, null).startsWith("openai · Daybreak only · "))
    }
}
