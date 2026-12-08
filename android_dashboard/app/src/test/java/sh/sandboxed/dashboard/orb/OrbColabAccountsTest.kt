package sh.sandboxed.dashboard.orb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same cases as the desktop's tests/colab-accounts.test.tsx. */
class OrbColabAccountsTest {
    private val fixture = OrbSpec.dict("fixtures/colab-accounts.json")
    private val response = OrbColabAccounts.parse(OrbJSON.dict(fixture["response"]))

    @Test
    fun labelsEachAccountLikeTheDesktop() {
        assertTrue(response.supportsOrder && response.supportsDisable)
        val expected = (fixture["expected"] as List<*>).mapNotNull { OrbJSON.dict(it) }
        assertEquals(expected.size, response.accounts.size)
        for (want in expected) {
            val a = response.accounts.first { it.email == OrbJSON.str(want, "email") }
            assertEquals(OrbJSON.str(want, "status"), OrbColabAccounts.status(a))
            assertEquals(OrbJSON.str(want, "status_label"), OrbColabAccounts.statusLabel(a))
            assertEquals(OrbJSON.str(want, "tier_label"), OrbColabAccounts.tierLabel(a.tier, a.quota, a.usable && !a.needsLogin && !a.disabled))
            assertEquals(OrbJSON.str(want, "usage_line"), OrbColabAccounts.usageLine(a))
            assertEquals(OrbJSON.int(want, "used_pct"), OrbColabAccounts.quotaUsedPct(a.quota))
            assertEquals(OrbJSON.str(want, "quota_summary"), OrbColabAccounts.quotaSummary(a.quota))
        }
    }

    @Test
    fun aNewOrderRenumbersPrioritiesFromOne() {
        val next = OrbColabAccounts.applyOrder(response.accounts,
            listOf("busy@example.com", "pro@example.com", "payg@example.com", "empty@example.com", "free@example.com", "off@example.com", "short@example.com"))
        assertEquals(listOf("busy@example.com" to 1, "pro@example.com" to 2, "payg@example.com" to 3, "empty@example.com" to 4, "free@example.com" to 5, "off@example.com" to 6, "short@example.com" to 7),
            next.map { it.email to it.priority })
    }
}
